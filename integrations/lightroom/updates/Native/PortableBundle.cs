using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

internal static class PortableBundle
{
    private const int BundleLimit = 160 * 1024 * 1024;
    private const int MetadataLimit = 8 * 1024;
    private const int FileCountLimit = 128;
    private const string FormatError = "LR_UPDATE_BUNDLE_FORMAT";
    private const string MismatchError = "LR_UPDATE_BUNDLE_MISMATCH";
    private const string StorageError = "LR_UPDATE_STORAGE";
    private const string MetadataName = "update.json";
    private const string ReleaseName = "bin/updates/Release.json";
    private const string OwnerName = "PreviewGenerator.owner";
    private const string VersionName = "PreviewGeneratorVersion.lua";
    private const string InfoName = "Info.lua";
    private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);

    private static readonly string[] RequiredFiles =
    {
        MetadataName, ReleaseName, OwnerName, VersionName, InfoName,
        "CheckUpdates.lua", "GeneratePreviews.lua", "LICENSES.txt", "OpenDiagnostics.lua",
        "PreviewGeneratorCatalog.lua", "PreviewGeneratorDiagnostics.lua", "PreviewGeneratorDialog.lua",
        "PreviewGeneratorExport.lua", "PreviewGeneratorExportPanel.lua", "PreviewGeneratorStrings.lua",
        "PreviewGeneratorWorker.lua", "TranslatedStrings_pl.txt", "Uninstall-PreviewGenerator.exe",
        "bin/PreviewGeneratorWorker.exe", "bin/updates/PreviewGeneratorUpdate.exe",
        "bin/codec/libraw.dll", "bin/codec/msvcp140.dll", "bin/codec/vcruntime140.dll", "bin/codec/vcruntime140_1.dll",
        "bin/codec/licencje/Kodek.txt", "bin/codec/licencje/LibRaw-COPYRIGHT.txt",
        "bin/codec/licencje/LibRaw-LICENSE.CDDL.txt", "ExportPresets/Oryginały RAW + WebP.lrtemplate"
    };

    private static readonly HashSet<string> RequiredFileNames = new HashSet<string>(RequiredFiles, StringComparer.Ordinal);
    private static readonly Regex ModuleName = new Regex(@"\APreviewGenerator[A-Z][A-Za-z0-9_]{0,63}\.lua\z");
    private static readonly Regex SourceArchiveName = new Regex(
        @"\Abin/codec/licencje/LibRaw-(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\.zip\z");

    private static readonly HashSet<string> MetadataKeys = new HashSet<string>(StringComparer.Ordinal)
    {
        "schema", "product", "platform", "version", "installerSha256"
    };

    private static readonly HashSet<string> ReleaseKeys = new HashSet<string>(StringComparer.Ordinal)
    {
        "installedVersion", "deliveryMode", "feedUrl", "manifestSignerSha256", "installerSignerSha256",
        "automaticPluginUpdate", "githubRepository"
    };

    private static readonly Regex HashPattern = new Regex(@"\A[a-f0-9]{64}\z");
    private static readonly Regex FeedPattern = new Regex(@"\Ahttps://[a-zA-Z0-9][a-zA-Z0-9.-]*(?::443)?/(?:[a-zA-Z0-9_-]+/)*latest\.p7m\z");
    private static readonly Regex StagePattern = new Regex(@"\A\.pg-stage-[a-f0-9]{32}\z");
    private static readonly Regex InfoVersionPattern = new Regex(
        @"(?m)^\s*local\s+version\s*=\s*\{\s*major\s*=\s*([0-9]+)\s*,\s*minor\s*=\s*([0-9]+)\s*,\s*revision\s*=\s*([0-9]+)\s*,\s*build\s*=\s*0\s*\}");

    // Both documents are shallow objects. Reject duplicate keys before a JSON serializer can coalesce them.
    private const string JsonWhitespace = "[ \\t\\r\\n]*";
    private const string JsonString = "\"(?:[^\"\\\\\\x00-\\x1f]|\\\\(?:[\"\\\\/bfnrt]|u[0-9A-Fa-f]{4}))*\"";
    private const string JsonArray = "\\[" + JsonWhitespace + "(?:" + JsonString + "(?:" + JsonWhitespace + "," +
        JsonWhitespace + JsonString + ")*" + JsonWhitespace + ")?\\]";
    private const string JsonProperty = "(?<key>" + JsonString + ")" + JsonWhitespace + ":" + JsonWhitespace +
        "(?:true|false|null|0|[1-9][0-9]*|" + JsonString + "|" + JsonArray + ")";
    private static readonly Regex JsonShape = new Regex("\\A" + JsonWhitespace + "\\{" + JsonWhitespace +
        JsonProperty + "(?:" + JsonWhitespace + "," + JsonWhitespace + JsonProperty + ")*" + JsonWhitespace +
        "\\}" + JsonWhitespace + "\\z", RegexOptions.CultureInvariant, TimeSpan.FromSeconds(1));

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, ExactSpelling = true)]
    private static extern bool CreateDirectoryW(string path, IntPtr security);

    internal static string Extract(byte[] zip, string stage, string version, string installerSha256, string feedUrl, string[] pins)
    {
        if (String.IsNullOrEmpty(stage))
            throw Failure(StorageError);
        return Process(zip, stage, version, installerSha256, feedUrl, pins);
    }

    // The local publisher runs the same validation on the bytes it is about to sign.
    internal static string Validate(byte[] zip, string version, string installerSha256, string feedUrl, string[] pins)
    {
        return Process(zip, null, version, installerSha256, feedUrl, pins);
    }

    internal static string[] RequiredPayloadFileNames()
    {
        var names = new List<string>(RequiredFiles);
        names.Remove(MetadataName);
        return names.ToArray();
    }

    internal static bool IsPayloadFile(string name)
    {
        return name != MetadataName &&
            (RequiredFileNames.Contains(name) || ModuleName.IsMatch(name) || SourceArchiveName.IsMatch(name));
    }

    private static string Process(byte[] zip, string stage, string version, string installerSha256, string feedUrl, string[] pins)
    {
        if (zip == null || zip.Length == 0 || zip.Length > BundleLimit)
            throw Failure(FormatError);

        bool created = false;
        bool complete = false;
        try
        {
            using (var buffer = new MemoryStream(zip, false))
            using (var archive = new ZipArchive(buffer, ZipArchiveMode.Read, false, Utf8))
            {
                var files = ReadEntries(archive);
                ValidateMetadata(files, version, installerSha256, feedUrl, pins);
                if (stage != null)
                {
                    stage = Path.GetFullPath(stage);
                    CreateStage(stage);
                    created = true;
                }

                var receipt = new StringBuilder();
                var chunk = new byte[64 * 1024];
                foreach (var file in files)
                {
                    if (file.Key == MetadataName)
                        continue;
                    using (var target = stage == null ? Stream.Null : OpenOutputFile(stage, file.Key))
                        receipt.Append(CopyAndHash(file.Value, target, chunk)).Append("  ").Append(file.Key).Append('\n');
                }

                using (var hash = SHA256.Create())
                {
                    string treeHash = Hex(hash.ComputeHash(Utf8.GetBytes(receipt.ToString())));
                    complete = true;
                    return treeHash;
                }
            }
        }
        catch (InvalidDataException error) { throw Failure(FormatError, error); }
        catch (DecoderFallbackException error) { throw Failure(FormatError, error); }
        catch (RegexMatchTimeoutException error) { throw Failure(FormatError, error); }
        catch (IOException error) { throw Failure(StorageError, error); }
        catch (UnauthorizedAccessException error) { throw Failure(StorageError, error); }
        catch (ArgumentException error) { throw Failure(created ? FormatError : StorageError, error); }
        finally
        {
            if (created && !complete)
                DeleteStage(stage);
        }
    }

    private static SortedDictionary<string, ZipArchiveEntry> ReadEntries(ZipArchive archive)
    {
        if (archive.Entries.Count < RequiredFiles.Length || archive.Entries.Count > FileCountLimit)
            throw Failure(FormatError);

        var files = new SortedDictionary<string, ZipArchiveEntry>(StringComparer.Ordinal);
        var windowsNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool haveSourceArchive = false;
        long total = 0;
        foreach (ZipArchiveEntry entry in archive.Entries)
        {
            string name = entry.FullName;
            // Both the DOS and Unix fields can identify special entries.
            int unixType = (entry.ExternalAttributes >> 16) & 0xF000;
            if ((name != MetadataName && !IsPayloadFile(name)) || !windowsNames.Add(name) ||
                (entry.ExternalAttributes & (int)(FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0 ||
                (unixType != 0 && unixType != 0x8000) || entry.Length <= 0 || entry.Length > BundleLimit - total)
                throw Failure(FormatError);
            if (SourceArchiveName.IsMatch(name))
            {
                if (haveSourceArchive)
                    throw Failure(FormatError);
                haveSourceArchive = true;
            }
            total += entry.Length;
            files.Add(name, entry);
        }
        foreach (string name in RequiredFiles)
            if (!files.ContainsKey(name))
                throw Failure(FormatError);
        return files;
    }

    private static void ValidateMetadata(SortedDictionary<string, ZipArchiveEntry> files, string version,
        string installerSha256, string feedUrl, string[] pins)
    {
        Version parsed;
        if (!Version.TryParse(version, out parsed) || parsed.Build < 0 || parsed.Revision >= 0 ||
            parsed.ToString() != version || !IsHash(installerSha256))
            throw Failure(MismatchError);

        var metadata = ReadJson(files[MetadataName], MetadataKeys, false);
        if (metadata.Count != MetadataKeys.Count || !Object.Equals(Property(metadata, "schema"), 1) ||
            !Object.Equals(Property(metadata, "product"), "lightroom-preview-generator") ||
            !Object.Equals(Property(metadata, "platform"), "windows-x64"))
            throw Failure(FormatError);
        if (!Object.Equals(Property(metadata, "version"), version) ||
            !Object.Equals(Property(metadata, "installerSha256"), installerSha256))
            throw Failure(MismatchError);

        var config = ReadJson(files[ReleaseName], ReleaseKeys, true);
        object installerPins = Property(config, "installerSignerSha256");
        var emptyPins = installerPins as object[];
        var actualPins = ReadPins(Property(config, "manifestSignerSha256") as object[]);
        var expectedPins = ReadPins(pins);
        string actualFeed = ReadFeed(Property(config, "feedUrl") as string);
        if (!Object.Equals(Property(config, "installedVersion"), version) ||
            !Object.Equals(Property(config, "deliveryMode"), "download") ||
            !Object.Equals(Property(config, "automaticPluginUpdate"), true) || Property(config, "githubRepository") != null ||
            (installerPins != null && (emptyPins == null || emptyPins.Length != 0)) ||
            actualFeed == null || actualFeed != ReadFeed(feedUrl) || !expectedPins.IsSubsetOf(actualPins))
            throw Failure(MismatchError);

        if (ReadText(files[OwnerName], false) != "com.previewgenerator.lightroom/1")
            throw Failure(FormatError);
        string info = ReadText(files[InfoName], true);
        var declared = InfoVersionPattern.Matches(info);
        if (ReadText(files[VersionName], true).Trim() != "return '" + version + "'" || declared.Count != 1 ||
            declared[0].Groups[1].Value + "." + declared[0].Groups[2].Value + "." + declared[0].Groups[3].Value != version)
            throw Failure(MismatchError);
    }

    private static Dictionary<string, object> ReadJson(ZipArchiveEntry entry, HashSet<string> allowedKeys, bool allowBom)
    {
        string text = ReadText(entry, allowBom);
        var shape = JsonShape.Match(text);
        if (!shape.Success)
            throw Failure(FormatError);

        var serializer = new JavaScriptSerializer { MaxJsonLength = MetadataLimit, RecursionLimit = 8 };
        var keys = new HashSet<string>(StringComparer.Ordinal);
        try
        {
            foreach (Capture capture in shape.Groups["key"].Captures)
            {
                string key = serializer.Deserialize<string>(capture.Value);
                if (!allowedKeys.Contains(key) || !keys.Add(key))
                    throw Failure(FormatError);
            }
            var data = serializer.DeserializeObject(text) as Dictionary<string, object>;
            if (data == null)
                throw Failure(FormatError);
            return data;
        }
        catch (ArgumentException error) { throw Failure(FormatError, error); }
    }

    private static string ReadText(ZipArchiveEntry entry, bool allowBom)
    {
        if (entry.Length > MetadataLimit)
            throw Failure(FormatError);
        using (var target = new MemoryStream((int)entry.Length))
        {
            CopyAndHash(entry, target, new byte[MetadataLimit]);
            string value = Utf8.GetString(target.ToArray());
            return allowBom && value.StartsWith("\uFEFF", StringComparison.Ordinal) ? value.Substring(1) : value;
        }
    }

    private static string ReadFeed(string value)
    {
        Uri uri;
        return value != null && value.Length <= 1024 && FeedPattern.IsMatch(value) &&
            Uri.TryCreate(value, UriKind.Absolute, out uri) && uri.HostNameType == UriHostNameType.Dns && !uri.IsLoopback
            ? uri.AbsoluteUri : null;
    }

    private static object Property(Dictionary<string, object> data, string key)
    {
        object value;
        data.TryGetValue(key, out value);
        return value;
    }

    private static HashSet<string> ReadPins(object[] values)
    {
        if (values == null || values.Length < 1 || values.Length > 4)
            throw Failure(MismatchError);
        var pins = new HashSet<string>(StringComparer.Ordinal);
        foreach (object value in values)
        {
            string pin = value as string;
            if (!IsHash(pin) || !pins.Add(pin))
                throw Failure(MismatchError);
        }
        return pins;
    }

    private static bool IsHash(string value)
    {
        return value != null && HashPattern.IsMatch(value);
    }

    private static string CopyAndHash(ZipArchiveEntry entry, Stream target, byte[] buffer)
    {
        using (var source = entry.Open())
        using (var hash = SHA256.Create())
        {
            long remaining = entry.Length;
            int count;
            while ((count = source.Read(buffer, 0, buffer.Length)) != 0)
            {
                remaining -= count;
                if (remaining < 0)
                    throw Failure(FormatError);
                hash.TransformBlock(buffer, 0, count, buffer, 0);
                target.Write(buffer, 0, count);
            }
            if (remaining != 0)
                throw Failure(FormatError);
            hash.TransformFinalBlock(buffer, 0, 0);
            var file = target as FileStream;
            if (file != null)
                file.Flush(true);
            return Hex(hash.Hash);
        }
    }

    private static void CreateStage(string stage)
    {
        if (!StagePattern.IsMatch(Path.GetFileName(stage)))
            throw Failure(StorageError);
        for (var directory = Directory.GetParent(stage); directory != null; directory = directory.Parent)
        {
            RequirePlainDirectory(directory.Attributes);
        }
        if (!CreateDirectoryW(stage, IntPtr.Zero))
            throw Failure(StorageError);
    }

    private static void RequirePlainDirectory(FileAttributes attributes)
    {
        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
            throw Failure(StorageError);
    }

    private static Stream OpenOutputFile(string stage, string relativePath)
    {
        const int alreadyExists = 183;
        string directory = stage;
        RequirePlainDirectory(File.GetAttributes(directory));
        string[] components = relativePath.Split('/');
        for (int i = 0; i < components.Length - 1; i++)
        {
            directory = Path.Combine(directory, components[i]);
            if (!CreateDirectoryW(directory, IntPtr.Zero) && Marshal.GetLastWin32Error() != alreadyExists)
                throw Failure(StorageError);
            RequirePlainDirectory(File.GetAttributes(directory));
        }
        string destination = Path.Combine(directory, components[components.Length - 1]);
        return File.Open(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None);
    }

    private static void DeleteStage(string stage)
    {
        try { Directory.Delete(stage, true); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static string Hex(byte[] value)
    {
        return BitConverter.ToString(value).Replace("-", "").ToLowerInvariant();
    }

    private static InvalidOperationException Failure(string code, Exception error = null)
    {
        return new InvalidOperationException(code, error);
    }
}
