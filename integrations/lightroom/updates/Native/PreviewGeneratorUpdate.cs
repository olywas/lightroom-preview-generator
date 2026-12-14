using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Cache;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using Microsoft.Win32.SafeHandles;

internal static class PreviewGeneratorUpdate
{
    private const int ManifestLimit = 64 * 1024;
    private const int PackageLimit = 160 * 1024 * 1024;
    private const string Sha256Oid = "2.16.840.1.101.3.4.2.1";
    private const string ConfigError = "LR_UPDATE_CONFIG";
    private const string ManifestError = "LR_UPDATE_FEED_FORMAT";
    private const string StorageError = "LR_UPDATE_STORAGE";
    private const string DownloadSizeError = "LR_UPDATE_DOWNLOAD_SIZE";
    private const string NetworkError = "LR_UPDATE_NETWORK";
    private const string HttpError = "LR_UPDATE_HTTP";
    private const string MarkError = "LR_UPDATE_DOWNLOAD_MARK";
    private const string PeError = "LR_UPDATE_PACKAGE_PE";
    private const string InternalError = "LR_UPDATE_INTERNAL";
    private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    private static readonly Regex VersionPattern = new Regex(@"\A(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\z");
    private static readonly Regex FeedPattern = new Regex(@"\Ahttps://[a-zA-Z0-9][a-zA-Z0-9.-]*(?::443)?/(?:[a-zA-Z0-9_-]+/)*latest\.p7m\z");
    private static readonly Regex HashPattern = new Regex(@"\A[a-f0-9]{64}\z");
    private static readonly Regex UnsafeChanges = new Regex(@"[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]");
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer
    {
        MaxJsonLength = ManifestLimit,
        RecursionLimit = 32
    };

    private sealed class UpdateFailure : Exception
    {
        public UpdateFailure(string code) : base(code) { }
    }

    private sealed class Channel
    {
        public Version Installed;
        public Uri Feed;
        public string[] ManifestPins;
    }

    private class ReleaseState
    {
        public Version Version;
        public string Sha256;
    }

    private sealed class Release : ReleaseState
    {
        public string File;
        public string Fingerprint;
        public long Size;
        public DateTimeOffset Expires;
        public string DeliveryMode;
        public Dictionary<string, object> Changes;
    }

    public static int Main(string[] args)
    {
        Console.OutputEncoding = Utf8;
        string language = "pl";
        Dictionary<string, object> result;
        try
        {
            var arguments = ParseArguments(args);
            language = arguments.ContainsKey("-Lang") ? arguments["-Lang"].ToLowerInvariant() : "pl";
            string release;
            arguments.TryGetValue("-Release", out release);
            result = Run(arguments["-Mode"].ToLowerInvariant(), language, release,
                Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Release.json"),
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Receive);
        }
        catch (Exception error)
        {
            string code = error is UpdateFailure ? error.Message : InternalError;
            string incident = Guid.NewGuid().ToString("N");
            result = new Dictionary<string, object>
            {
                { "status", "ERROR" }, { "code", code }, { "id", incident },
                { "message", Message(code, language) + " [" + code + " / " + incident + "]" }
            };
        }

        Console.WriteLine(Json.Serialize(result));
        return 0;
    }

    private static Dictionary<string, string> ParseArguments(string[] args)
    {
        const string code = "LR_UPDATE_ARGUMENTS";
        var parsed = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < args.Length; i += 2)
        {
            string key = args[i];
            if (i + 1 == args.Length || parsed.ContainsKey(key) ||
                (!key.Equals("-Mode", StringComparison.OrdinalIgnoreCase) &&
                 !key.Equals("-Lang", StringComparison.OrdinalIgnoreCase) &&
                 !key.Equals("-Release", StringComparison.OrdinalIgnoreCase)))
                throw new UpdateFailure(code);
            parsed.Add(key, args[i + 1]);
        }
        if (!parsed.ContainsKey("-Mode"))
            throw new UpdateFailure(code);
        return parsed;
    }

    internal static Dictionary<string, object> Run(string mode, string language, string approved,
        string configPath, string localAppData, Action<Uri, Stream, long, int> receive)
    {
        if ((mode != "check" && mode != "install") || (language != "pl" && language != "en"))
            throw new UpdateFailure("LR_UPDATE_ARGUMENTS");
        Channel channel = ReadConfig(configPath);
        if (channel == null)
            return Reply("UNCONFIGURED", "LR_UPDATE_UNCONFIGURED", language);
        if (mode == "install" && !IsHash(approved))
            throw new UpdateFailure("LR_UPDATE_APPROVAL_REQUIRED");
        if (!Environment.Is64BitProcess)
            throw new UpdateFailure("LR_UPDATE_PLATFORM");
        if (string.IsNullOrWhiteSpace(localAppData))
            throw new UpdateFailure(StorageError);

        string directory = EnsureDirectory(Path.Combine(localAppData, "PreviewGeneratorUpdates"));
        using (AcquireLock(Path.Combine(directory, "update.lock")))
        {
            Release release;
            using (var manifest = new MemoryStream())
            {
                receive(new Uri(channel.Feed, "latest.p7m"), manifest, ManifestLimit, 12000);
                release = ReadManifest(manifest.ToArray(), channel.ManifestPins, DateTimeOffset.UtcNow);
            }
            if (release.DeliveryMode != "download")
                throw new UpdateFailure("LR_UPDATE_DELIVERY_MODE");

            string statePath = Path.Combine(directory, "latest.json");
            ReleaseState previous = ReadState(statePath);
            if ((mode == "install" && release.Version < channel.Installed) ||
                (previous != null && release.Version < previous.Version))
                throw new UpdateFailure("LR_UPDATE_DOWNGRADE");
            if (previous != null && release.Version == previous.Version && release.Sha256 != previous.Sha256)
                throw new UpdateFailure("LR_UPDATE_RELEASE_CHANGED");
            if (previous == null || release.Version > previous.Version)
                WriteState(statePath, release);
            if (mode == "install" && approved != release.Fingerprint)
                throw new UpdateFailure("LR_UPDATE_RELEASE_CHANGED");
            if (release.Version == channel.Installed)
                return VersionReply("CURRENT", "LR_UPDATE_CURRENT", language, channel, release);
            if (release.Version < channel.Installed)
                return VersionReply("CURRENT", "LR_UPDATE_LOCAL_NEWER", language, channel, release);
            if (mode == "check")
            {
                var result = VersionReply("UPDATE", "LR_UPDATE_AVAILABLE", language, channel, release);
                string message = (string)result["message"];
                if (release.Changes != null)
                    message += " " + ((string)release.Changes[language]).Trim();
                result["message"] = message + " " + Message("LR_UPDATE_NEXT_DOWNLOAD", language);
                result["release"] = release.Fingerprint;
                result["version"] = release.Version.ToString();
                return result;
            }

            string downloads = EnsureDirectory(Path.Combine(directory, "downloads"));
            SaveInstaller(channel, release, downloads, receive);
            var downloaded = VersionReply("OK", "LR_UPDATE_DOWNLOADED", language, channel, release);
            downloaded["output"] = downloads;
            return downloaded;
        }
    }

    private static Dictionary<string, object> ReadObject(byte[] bytes, string code, bool allowBom)
    {
        string text = Utf8.GetString(bytes);
        if (allowBom)
            text = text.TrimStart('\uFEFF');
        var data = Json.DeserializeObject(text) as Dictionary<string, object>;
        if (data == null)
            throw new UpdateFailure(code);
        return data;
    }

    private static byte[] ReadSmallFile(string path, int limit, string code)
    {
        using (var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            if (file.Length > limit)
                throw new UpdateFailure(code);
            using (var reader = new BinaryReader(file))
                return reader.ReadBytes((int)file.Length);
        }
    }

    private static object Property(Dictionary<string, object> data, string key)
    {
        object value;
        data.TryGetValue(key, out value);
        return value;
    }

    private static bool IsHash(string value)
    {
        return value != null && HashPattern.IsMatch(value);
    }

    private static Version ParseVersion(object value, string code)
    {
        var text = value as string;
        Version version;
        if (text == null || !VersionPattern.IsMatch(text) || !Version.TryParse(text, out version))
            throw new UpdateFailure(code);
        return version;
    }

    private static Channel ReadConfig(string path)
    {
        try
        {
            var config = ReadObject(ReadSmallFile(path, 8 * 1024, ConfigError), ConfigError, true);
            var installed = ParseVersion(Property(config, "installedVersion"), ConfigError);
            object mode = Property(config, "deliveryMode");
            object repository = Property(config, "githubRepository");
            object feed = Property(config, "feedUrl");
            object installers = Property(config, "installerSignerSha256");
            var manifestPins = Property(config, "manifestSignerSha256") as object[];
            var installerPins = installers as object[];
            if ((mode == null || Equals(mode, "install")) && repository == null && feed == null &&
                manifestPins != null && manifestPins.Length == 0 && installerPins != null && installerPins.Length == 0)
                return null;

            if (!Equals(mode, "download") || repository != null ||
                (installers != null && (installerPins == null || installerPins.Length != 0)) ||
                manifestPins == null || manifestPins.Length < 1 || manifestPins.Length > 4)
                throw new UpdateFailure(ConfigError);
            var pins = new string[manifestPins.Length];
            for (int i = 0; i < pins.Length; i++)
            {
                pins[i] = manifestPins[i] as string;
                if (!IsHash(pins[i]))
                    throw new UpdateFailure(ConfigError);
            }

            var address = feed as string;
            Uri uri;
            if (address == null || address.Length > 1024 || !FeedPattern.IsMatch(address) ||
                !Uri.TryCreate(address, UriKind.Absolute, out uri) ||
                uri.HostNameType != UriHostNameType.Dns || uri.IsLoopback)
                throw new UpdateFailure(ConfigError);
            return new Channel { Installed = installed, Feed = uri, ManifestPins = pins };
        }
        catch (Exception)
        {
            throw new UpdateFailure(ConfigError);
        }
    }

    private static byte[] VerifyCms(byte[] bytes, string[] pins, DateTimeOffset now)
    {
        const string code = "LR_UPDATE_FEED_SIGNATURE";
        try
        {
            var cms = new SignedCms();
            cms.Decode(bytes);
            if (cms.Detached || cms.ContentInfo.ContentType.Value != "1.2.840.113549.1.7.1" ||
                cms.SignerInfos.Count != 1)
                throw new UpdateFailure(code);

            var signer = cms.SignerInfos[0];
            using (var certificate = signer.Certificate)
            {
                if (signer.DigestAlgorithm.Value != Sha256Oid || certificate == null ||
                    Array.IndexOf(pins, Hash(certificate.RawData)) < 0 ||
                    now.UtcDateTime < certificate.NotBefore.ToUniversalTime() ||
                    now.UtcDateTime > certificate.NotAfter.ToUniversalTime())
                    throw new UpdateFailure(code);
                // The pinned certificate is the trust anchor for this release channel.
                cms.CheckSignature(true);
            }
            return cms.ContentInfo.Content;
        }
        catch (Exception)
        {
            throw new UpdateFailure(code);
        }
    }

    private static Release ReadManifest(byte[] bytes, string[] pins, DateTimeOffset now)
    {
        if (bytes.Length == 0 || bytes.Length > ManifestLimit)
            throw new UpdateFailure(ManifestError);
        byte[] content = VerifyCms(bytes, pins, now);
        var release = new Release();
        DateTimeOffset issued;
        try
        {
            var data = ReadObject(content, ManifestError, false);
            object size = Property(data, "size");
            release.Sha256 = Property(data, "sha256") as string;
            if (!Equals(Property(data, "schema"), 1) || !Equals(Property(data, "product"), "lightroom-preview-generator") ||
                !Equals(Property(data, "platform"), "windows-x64") || (!(size is int) && !(size is long)) ||
                !IsHash(release.Sha256))
                throw new UpdateFailure(ManifestError);
            release.Size = Convert.ToInt64(size, CultureInfo.InvariantCulture);
            if (release.Size <= 0 || release.Size > PackageLimit)
                throw new UpdateFailure(ManifestError);
            release.Version = ParseVersion(Property(data, "version"), ManifestError);
            release.File = Property(data, "file") as string;
            release.DeliveryMode = data.ContainsKey("deliveryMode") ? data["deliveryMode"] as string : "install";
            if (release.DeliveryMode != "download" && release.DeliveryMode != "install")
                throw new UpdateFailure(ManifestError);
            if (data.ContainsKey("changes"))
            {
                release.Changes = data["changes"] as Dictionary<string, object>;
                if (release.Changes == null || release.Changes.Count != 2)
                    throw new UpdateFailure(ManifestError);
                foreach (string language in new[] { "pl", "en" })
                {
                    var change = Property(release.Changes, language) as string;
                    if (string.IsNullOrWhiteSpace(change) || change.Length > 500 || UnsafeChanges.IsMatch(change))
                        throw new UpdateFailure(ManifestError);
                }
            }
            issued = ParseDate(Property(data, "issued") as string);
            release.Expires = ParseDate(Property(data, "expires") as string);
        }
        catch (Exception)
        {
            throw new UpdateFailure(ManifestError);
        }

        if (release.File != "PreviewGenerator-Setup-" + release.Version + "-x64.exe")
            throw new UpdateFailure("LR_UPDATE_FEED_NAME");
        int maxDays = release.DeliveryMode == "download" ? 180 : 31;
        if (now >= release.Expires || issued > now.AddMinutes(5) || release.Expires <= issued ||
            release.Expires - issued > TimeSpan.FromDays(maxDays))
            throw new UpdateFailure("LR_UPDATE_FEED_EXPIRED");
        release.Fingerprint = Hash(content);
        return release;
    }

    private static DateTimeOffset ParseDate(string value)
    {
        return DateTimeOffset.ParseExact(value, "yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal);
    }

    private static string Hash(byte[] bytes)
    {
        using (var stream = new MemoryStream(bytes, false))
            return Hash(stream);
    }

    private static string Hash(Stream stream)
    {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
    }

    internal static void Receive(Uri uri, Stream destination, long limit, int timeoutMs)
    {
        var clock = Stopwatch.StartNew();
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        var request = (HttpWebRequest)WebRequest.Create(uri);
        request.Method = "GET";
        request.AllowAutoRedirect = false;
        request.UseDefaultCredentials = false;
        request.Proxy = null;
        request.ReadWriteTimeout = 5000;
        request.CachePolicy = new RequestCachePolicy(RequestCacheLevel.NoCacheNoStore);
        try
        {
            var pending = request.GetResponseAsync();
            if (Task.WhenAny(pending, Task.Delay(Math.Min(8000, timeoutMs))).GetAwaiter().GetResult() != pending)
                throw new UpdateFailure(NetworkError);
            using (var response = (HttpWebResponse)pending.GetAwaiter().GetResult())
            {
                if (response.StatusCode != HttpStatusCode.OK)
                    throw new UpdateFailure(HttpError);
                if (response.ContentLength > limit)
                    throw new UpdateFailure(DownloadSizeError);
                using (var stream = response.GetResponseStream())
                {
                    long total = 0;
                    var buffer = new byte[65536];
                    while (true)
                    {
                        long remaining = timeoutMs - clock.ElapsedMilliseconds;
                        if (remaining <= 0)
                            throw new UpdateFailure(NetworkError);
                        stream.ReadTimeout = (int)Math.Min(5000, remaining);
                        int count = stream.Read(buffer, 0, buffer.Length);
                        if (count == 0)
                            break;
                        total += count;
                        if (total > limit)
                            throw new UpdateFailure(DownloadSizeError);
                        try { destination.Write(buffer, 0, count); }
                        catch (IOException) { throw new UpdateFailure(StorageError); }
                    }
                    if (response.ContentLength >= 0 && total != response.ContentLength)
                        throw new UpdateFailure(DownloadSizeError);
                }
            }
        }
        catch (WebException error)
        {
            if (error.Response == null)
                throw new UpdateFailure(NetworkError);
            error.Response.Dispose();
            throw new UpdateFailure(HttpError);
        }
        catch (IOException)
        {
            throw new UpdateFailure(NetworkError);
        }
        finally
        {
            request.Abort();
        }
    }

    private static string EnsureDirectory(string path)
    {
        try
        {
            var directory = Directory.CreateDirectory(path);
            if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new UpdateFailure(StorageError);
            return directory.FullName;
        }
        catch (Exception)
        {
            throw new UpdateFailure(StorageError);
        }
    }

    private static bool PlainFileExists(string path)
    {
        FileAttributes attributes;
        try { attributes = File.GetAttributes(path); }
        catch (FileNotFoundException) { return false; }
        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new UpdateFailure(StorageError);
        return true;
    }

    private static FileStream AcquireLock(string path)
    {
        try
        {
            PlainFileExists(path);
            return File.Open(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        }
        catch (IOException error)
        {
            const int sharingViolation = unchecked((int)0x80070020);
            const int lockViolation = unchecked((int)0x80070021);
            throw new UpdateFailure(error.HResult == sharingViolation || error.HResult == lockViolation
                ? "LR_UPDATE_BUSY" : StorageError);
        }
        catch (Exception)
        {
            throw new UpdateFailure(StorageError);
        }
    }

    private static ReleaseState ReadState(string path)
    {
        try
        {
            if (!PlainFileExists(path))
                return null;
            var state = ReadObject(ReadSmallFile(path, 2 * 1024, StorageError), StorageError, false);
            var hash = Property(state, "sha256") as string;
            if (!IsHash(hash))
                throw new UpdateFailure(StorageError);
            return new ReleaseState { Version = ParseVersion(Property(state, "version"), StorageError), Sha256 = hash };
        }
        catch (Exception)
        {
            throw new UpdateFailure(StorageError);
        }
    }

    private static void PublishFile(string source, string destination)
    {
        if (PlainFileExists(destination))
            File.Replace(source, destination, null);
        else
            File.Move(source, destination);
    }

    private static void DeletePending(string path)
    {
        try { File.Delete(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static void WriteState(string path, Release release)
    {
        string pending = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        bool created = false;
        try
        {
            byte[] data = Utf8.GetBytes(Json.Serialize(new { version = release.Version.ToString(), sha256 = release.Sha256 }));
            using (var file = File.Open(pending, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                created = true;
                file.Write(data, 0, data.Length);
                file.Flush(true);
            }
            PublishFile(pending, path);
            created = false;
        }
        catch (Exception)
        {
            throw new UpdateFailure(StorageError);
        }
        finally
        {
            if (created)
                DeletePending(pending);
        }
    }

    private static void ValidateInstaller(string path, FileStream stream, Release release)
    {
        if (stream.Length != release.Size)
            throw new UpdateFailure(DownloadSizeError);
        if (Hash(stream) != release.Sha256)
            throw new UpdateFailure("LR_UPDATE_PACKAGE_HASH");
        using (var reader = new BinaryReader(stream, Encoding.ASCII, true))
        {
            stream.Position = 0;
            if (stream.Length < 64 || reader.ReadUInt16() != 0x5a4d)
                throw new UpdateFailure(PeError);
            stream.Position = 60;
            long offset = reader.ReadUInt32();
            if (offset < 64 || offset > stream.Length - 26)
                throw new UpdateFailure(PeError);
            stream.Position = offset;
            if (reader.ReadUInt32() != 0x00004550)
                throw new UpdateFailure(PeError);
            int machine = reader.ReadUInt16();
            int sections = reader.ReadUInt16();
            stream.Position = offset + 20;
            int optionalSize = reader.ReadUInt16();
            int flags = reader.ReadUInt16();
            int format = reader.ReadUInt16();
            bool windowsImage = (machine == 0x014c && format == 0x010b && optionalSize >= 96) ||
                (machine == 0x8664 && format == 0x020b && optionalSize >= 112);
            if (!windowsImage || (flags & 0x0002) == 0 || (flags & 0x2000) != 0 ||
                sections == 0 || offset + 24 + optionalSize + 40 * sections > stream.Length)
                throw new UpdateFailure(PeError);
        }

        var version = FileVersionInfo.GetVersionInfo(path);
        if (version.ProductName != "Preview Generator" || version.ProductVersion != release.Version.ToString() ||
            version.FileMajorPart != release.Version.Major || version.FileMinorPart != release.Version.Minor ||
            version.FileBuildPart != release.Version.Build || version.FilePrivatePart != 0)
            throw new UpdateFailure("LR_UPDATE_PACKAGE_VERSION");
        if (DateTimeOffset.UtcNow >= release.Expires)
            throw new UpdateFailure("LR_UPDATE_FEED_EXPIRED");
    }

    private const string ZoneIdentifier = "[ZoneTransfer]\r\nZoneId=3\r\n";

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string fileName, uint access, uint share,
        IntPtr security, uint disposition, uint flags, IntPtr template);

    // Framework FileStream paths do not accept alternate data stream names. Open the stream by handle.
    private static FileStream OpenZoneIdentifier(string path, bool write)
    {
        const uint genericRead = 0x80000000;
        const uint genericWrite = 0x40000000;
        const uint createAlways = 2;
        const uint openExisting = 3;
        const uint openReparsePoint = 0x00200000;
        SafeFileHandle handle = CreateFileW(path + ":Zone.Identifier", write ? genericWrite : genericRead,
            0, IntPtr.Zero, write ? createAlways : openExisting, openReparsePoint, IntPtr.Zero);
        try
        {
            if (handle.IsInvalid)
                throw new UpdateFailure(MarkError);
            return new FileStream(handle, write ? FileAccess.Write : FileAccess.Read);
        }
        catch
        {
            handle.Dispose();
            throw;
        }
    }

    internal static string ReadZoneIdentifier(string path)
    {
        using (var stream = OpenZoneIdentifier(path, false))
        {
            if (stream.Length != ZoneIdentifier.Length)
                throw new UpdateFailure(MarkError);
            using (var reader = new StreamReader(stream, Encoding.ASCII, false))
                return reader.ReadToEnd();
        }
    }

    private static void MarkDownload(string path)
    {
        try
        {
            using (var stream = OpenZoneIdentifier(path, true))
            {
                var bytes = Encoding.ASCII.GetBytes(ZoneIdentifier);
                stream.Write(bytes, 0, bytes.Length);
                stream.Flush(true);
            }
            if (ReadZoneIdentifier(path) != ZoneIdentifier)
                throw new UpdateFailure(MarkError);
        }
        catch (Exception)
        {
            throw new UpdateFailure(MarkError);
        }
    }

    private static void SaveInstaller(Channel channel, Release release, string directory,
        Action<Uri, Stream, long, int> receive)
    {
        string pending = Path.Combine(directory, Guid.NewGuid().ToString("N") + ".pending");
        bool created = false;
        try
        {
            for (var entry = new DirectoryInfo(directory); entry != null; entry = entry.Parent)
            {
                if ((entry.Attributes & FileAttributes.ReparsePoint) != 0)
                    throw new UpdateFailure(StorageError);
            }
            using (var file = File.Open(pending, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                created = true;
                receive(new Uri(channel.Feed, release.File), file, release.Size, 120000);
                file.Flush(true);
            }
            using (var file = File.Open(pending, FileMode.Open, FileAccess.Read, FileShare.Read))
                ValidateInstaller(pending, file, release);
            MarkDownload(pending);
            PublishFile(pending, Path.Combine(directory, release.File));
            created = false;
        }
        catch (IOException)
        {
            throw new UpdateFailure(StorageError);
        }
        catch (UnauthorizedAccessException)
        {
            throw new UpdateFailure(StorageError);
        }
        finally
        {
            if (created)
                DeletePending(pending);
        }
    }

    private static Dictionary<string, object> Reply(string status, string code, string language)
    {
        return new Dictionary<string, object>
        {
            { "status", status }, { "code", code }, { "message", Message(code, language) }
        };
    }

    private static string Message(string code, string language)
    {
        return Messages[code][language == "en" ? 1 : 0];
    }

    private static Dictionary<string, object> VersionReply(string status, string code, string language,
        Channel channel, Release release)
    {
        string host = channel.Feed.Host;
        bool github = host == "github.com" || host == "gist.github.com" ||
            host == "gist.githubusercontent.com" || host == "raw.githubusercontent.com";
        string source = language == "en"
            ? (github ? "in the GitHub update channel" : "in the update channel")
            : (github ? "w kanale aktualizacji na GitHubie" : "w kanale aktualizacji");
        var result = Reply(status, code, language);
        result["message"] = string.Format(CultureInfo.InvariantCulture, (string)result["message"],
            channel.Installed, release.Version, source);
        return result;
    }

    private static readonly Dictionary<string, string[]> Messages = new Dictionary<string, string[]>
    {
        { "LR_UPDATE_UNCONFIGURED", new[]
            {
                "Kanał aktualizacji nie jest skonfigurowany. Obecna wersja działa lokalnie.",
                "The update channel is not configured. The current version works locally."
            }
        },
        { "LR_UPDATE_CURRENT", new[]
            {
                "Masz najnowszą wersję Preview Generator {0}. Tę samą wersję {1} potwierdzono {2}.",
                "You have the latest Preview Generator version, {0}. Version {1} is confirmed {2}."
            }
        },
        { "LR_UPDATE_AVAILABLE", new[]
            {
                "Używasz Preview Generator {0}. Najnowsza wersja dostępna {2} to {1}.",
                "You are using Preview Generator {0}. The latest version available {2} is {1}."
            }
        },
        { "LR_UPDATE_LOCAL_NEWER", new[]
            {
                "Używasz Preview Generator {0}. To wersja nowsza niż {1} dostępna {2}.",
                "You are using Preview Generator {0}. This is newer than version {1} available {2}."
            }
        },
        { "LR_UPDATE_NEXT_DOWNLOAD", new[]
            {
                "Po potwierdzeniu instalator zostanie pobrany. Zamknij Lightroom Classic przed jego ręcznym uruchomieniem.",
                "The installer will be downloaded after confirmation. Close Lightroom Classic before starting it manually."
            }
        },
        { "LR_UPDATE_DOWNLOADED", new[]
            {
                "Używasz Preview Generator {0}. Pobrano i sprawdzono instalator najnowszej wersji {1} dostępnej {2}. Zamknij Lightroom Classic, otwórz folder pobrania i uruchom instalator.",
                "You are using Preview Generator {0}. The installer for the latest version {1} available {2} was downloaded and verified. Close Lightroom Classic, open the download folder, and run the installer."
            }
        },
        { "LR_UPDATE_ARGUMENTS", new[]
            {
                "Polecenie aktualizacji jest nieprawidłowe. Otwórz aktualizacje ponownie w Lightroom Classic.",
                "The update command is invalid. Open updates again from Lightroom Classic."
            }
        },
        { "LR_UPDATE_CONFIG", new[]
            {
                "Konfiguracja aktualizacji jest niekompletna lub uszkodzona. Poproś wydawcę o sprawdzony instalator.",
                "The update configuration is incomplete or damaged. Ask the publisher for a verified installer."
            }
        },
        { "LR_UPDATE_PLATFORM", new[]
            {
                "Aktualizator wymaga 64-bitowego Windows. Poproś wydawcę o sprawdzony instalator.",
                "The updater requires 64-bit Windows. Ask the publisher for a verified installer."
            }
        },
        { "LR_UPDATE_APPROVAL_REQUIRED", new[]
            {
                "Brakuje potwierdzenia wersji. Sprawdź aktualizacje ponownie w Lightroom Classic.",
                "No update version was confirmed. Check for updates again in Lightroom Classic."
            }
        },
        { "LR_UPDATE_NETWORK", new[]
            {
                "Nie udało się połączyć z kanałem aktualizacji lub zakończyć pobierania w terminie. Sprawdź połączenie i spróbuj ponownie.",
                "The update channel did not respond or the download timed out. Check your connection and try again."
            }
        },
        { "LR_UPDATE_HTTP", new[]
            {
                "Kanał nie udostępnił pliku pod zaufanym adresem. Spróbuj ponownie później.",
                "The channel did not serve the file at the trusted address. Try again later."
            }
        },
        { "LR_UPDATE_DOWNLOAD_SIZE", new[]
            {
                "Rozmiar pobranego pliku przekracza limit lub różni się od oczekiwanego. Spróbuj ponownie później.",
                "The downloaded file exceeds its limit or has the wrong size. Try again later."
            }
        },
        { "LR_UPDATE_FEED_FORMAT", new[]
            {
                "Wykaz aktualizacji ma nieprawidłową zawartość. Skontaktuj się z wydawcą.",
                "The update manifest contains invalid data. Contact the publisher."
            }
        },
        { "LR_UPDATE_FEED_SIGNATURE", new[]
            {
                "Nie potwierdzono podpisu wykazu aktualizacji. Skontaktuj się z wydawcą.",
                "The update manifest signature could not be verified. Contact the publisher."
            }
        },
        { "LR_UPDATE_FEED_NAME", new[]
            {
                "Nazwa pliku instalatora różni się od oczekiwanej. Skontaktuj się z wydawcą.",
                "The installer file name differs from the expected name. Contact the publisher."
            }
        },
        { "LR_UPDATE_FEED_EXPIRED", new[]
            {
                "Wykaz aktualizacji jest poza okresem ważności. Sprawdź zegar systemowy i spróbuj ponownie później.",
                "The update manifest is outside its validity period. Check your system clock and try again later."
            }
        },
        { "LR_UPDATE_DELIVERY_MODE", new[]
            {
                "Sposób dostarczenia wydania różni się od konfiguracji wtyczki. Skontaktuj się z wydawcą.",
                "The release delivery method differs from the plug-in configuration. Contact the publisher."
            }
        },
        { "LR_UPDATE_DOWNGRADE", new[]
            {
                "Kanał zwrócił starszą wersję. Skontaktuj się z wydawcą.",
                "The channel returned an older version. Contact the publisher."
            }
        },
        { "LR_UPDATE_RELEASE_CHANGED", new[]
            {
                "Wydanie zmieniło się od poprzedniego sprawdzenia. Sprawdź aktualizacje ponownie.",
                "The release changed since the previous check. Check for updates again."
            }
        },
        { "LR_UPDATE_STORAGE", new[]
            {
                "Nie udało się zapisać lub odczytać lokalnych plików aktualizacji. Sprawdź wolne miejsce i dostęp do profilu Windows, potem spróbuj ponownie.",
                "Local update files could not be read or written. Check disk space and access to your Windows profile, then try again."
            }
        },
        { "LR_UPDATE_BUSY", new[]
            {
                "Inna aktualizacja korzysta z lokalnych plików. Zakończ ją lub spróbuj ponownie później.",
                "Another update is using the local update files. Finish it or try again later."
            }
        },
        { "LR_UPDATE_PACKAGE_HASH", new[]
            {
                "Pobrany instalator różni się od podpisanego wykazu. Skontaktuj się z wydawcą.",
                "The downloaded installer differs from the signed manifest. Contact the publisher."
            }
        },
        { "LR_UPDATE_PACKAGE_PE", new[]
            {
                "Pobrany plik nie jest prawidłowym instalatorem Windows. Skontaktuj się z wydawcą.",
                "The downloaded file is not a valid Windows installer. Contact the publisher."
            }
        },
        { "LR_UPDATE_DOWNLOAD_MARK", new[]
            {
                "Nie udało się dodać oznaczenia pliku z internetu. Zapis instalatora wymaga folderu obsługującego to oznaczenie.",
                "The installer could not be marked as a file from the Internet. Saving requires a folder that supports this mark."
            }
        },
        { "LR_UPDATE_PACKAGE_VERSION", new[]
            {
                "Metadane instalatora różnią się od podpisanego wydania. Skontaktuj się z wydawcą.",
                "The installer metadata differs from the signed release. Contact the publisher."
            }
        },
        { "LR_UPDATE_INTERNAL", new[]
            {
                "Nie udało się wykonać aktualizacji z powodu błędu modułu. Spróbuj ponownie lub podaj kod wydawcy.",
                "A module error prevented the update. Try again or share the code with the publisher."
            }
        },
    };
}
