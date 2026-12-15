using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

[assembly: AssemblyProduct("Preview Generator")]
[assembly: AssemblyFileVersion("0.2.0.0")]
[assembly: AssemblyInformationalVersion("0.2.0")]

internal static class TestUpdate
{
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    private static readonly string Feed = "https://gist.githubusercontent.com/example/lightroom/raw/latest.p7m";
    private static readonly string Sha256 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    private static DateTimeOffset now;
    private static X509Certificate2 certificate;
    private static string config;
    private static string local;
    private static byte[] signed;
    private static byte[] package;
    private static int packageRequests;

    public static int Main(string[] args)
    {
        if (args.Length != 1)
            throw new ArgumentException("Supply an isolated workspace directory.");
        string root = Path.Combine(Path.GetFullPath(args[0]), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        config = Path.Combine(root, "Release.json");
        local = Path.Combine(root, "local");
        try
        {
            now = DateTimeOffset.UtcNow;
            using (var key = new RSACng(2048))
            {
                var request = new CertificateRequest("CN=Native updater test", key,
                    HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                using (certificate = request.CreateSelfSigned(now.AddDays(-1), now.AddDays(200)))
                {
                    Configure(Feed, Hash(certificate.RawData));
                    Require("approval before network", "LR_UPDATE_APPROVAL_REQUIRED",
                        () => Run("install", null));
                    VerifyManifestRules();
                    VerifyVersionMessages();
                    VerifyInstallRules();
                    VerifyTransportRules();
                    VerifyAutomaticUpdateRules();
                }
            }
            Console.WriteLine("Native updater offline tests passed.");
            return 0;
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }

    private static void VerifyManifestRules()
    {
        package = File.ReadAllBytes(Assembly.GetExecutingAssembly().Location);
        var manifest = Manifest();
        string release = Sign(manifest);

        Configure("https://127.0.0.1/latest.p7m", Hash(certificate.RawData));
        Require("Reject loopback feed", "LR_UPDATE_CONFIG", () => Run("check", null));
        Configure(Feed, Sha256);
        Require("Reject unexpected signer", "LR_UPDATE_FEED_SIGNATURE", () => Run("check", null));
        Configure(Feed, Hash(certificate.RawData));

        signed = new byte[] { 1, 2, 3 };
        Require("Reject damaged CMS", "LR_UPDATE_FEED_SIGNATURE", () => Run("check", null));
        manifest["size"] = 160L * 1024 * 1024 + 1;
        Sign(manifest);
        Require("Reject signed oversized installer", "LR_UPDATE_FEED_FORMAT", () => Run("check", null));
        manifest["size"] = package.Length;

        manifest["file"] = "../PreviewGenerator-Setup-0.2.0-x64.exe";
        Sign(manifest);
        Require("Reject signed path traversal", "LR_UPDATE_FEED_NAME", () => Run("check", null));
        manifest["file"] = "PreviewGenerator-Setup-0.2.0-x64.exe";

        manifest["expires"] = Timestamp(now.AddDays(181));
        Sign(manifest);
        Require("Reject excessive manifest lifetime", "LR_UPDATE_FEED_EXPIRED", () => Run("check", null));
        manifest["expires"] = Timestamp(now.AddDays(179));
        manifest["deliveryMode"] = "install";
        manifest["expires"] = Timestamp(now.AddDays(1));
        Sign(manifest);
        Require("Reject installation mode", "LR_UPDATE_DELIVERY_MODE", () => Run("check", null));

        manifest = Manifest();
        manifest["changes"] = new { pl = "Przerwa\nwiersza", en = "English" };
        Sign(manifest);
        Require("Reject multiline release notes", "LR_UPDATE_FEED_FORMAT", () => Run("check", null));

        string state = StatePath();
        Directory.CreateDirectory(Path.GetDirectoryName(state));
        File.WriteAllText(state, "{\"version\":\"0.2.1\",\"sha256\":\"" + Sha256 + "\"}");
        Equal(release, Sign(Manifest()), "Content fingerprint is reproducible");
        Require("Reject downgrade from PowerShell state", "LR_UPDATE_DOWNGRADE", () => Run("check", null));
        File.WriteAllText(state, "{\"version\":\"0.2.0\",\"sha256\":\"" + Sha256 + "\"}");
        Require("Reject reused version with new bytes", "LR_UPDATE_RELEASE_CHANGED", () => Run("check", null));
        File.WriteAllText(state, "{\"version\":\"0.1.1\",\"sha256\":\"" + Sha256 + "\"}");
        using (File.Open(Path.Combine(Path.GetDirectoryName(state), "update.lock"),
            FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None))
        {
            Require("Respect the previous updater lock", "LR_UPDATE_BUSY", () => Run("check", null));
        }
        var result = Run("check", null);
        Equal("UPDATE", result["status"], "Offer update");
        Equal("0.2.0", result["version"], "Exact release version");
        Equal(release, result["release"], "Exact fingerprint in reply");
        if (!((string)result["message"]).Contains("Poprawiono podgląd.") ||
            result.ContainsKey("changes") || result.ContainsKey("deliveryMode"))
            throw new Exception("Signed Polish changes must appear only in the message.");
        Equal("0.2.0", Json.Deserialize<Dictionary<string, string>>(File.ReadAllText(state))["version"],
            "Atomic state compatible with PowerShell");
        Configure(Feed, Hash(certificate.RawData), "0.2.0");
        Equal("CURRENT", Run("check", null)["status"], "Use installed version from Release.json");
        Configure(Feed, Hash(certificate.RawData));
    }

    private static void VerifyVersionMessages()
    {
        string release = Sign(Manifest());
        Configure(Feed, Hash(certificate.RawData), "0.2.0");
        foreach (string language in new[] { "pl", "en" })
        {
            var current = Run("check", null, language);
            Equal("CURRENT", current["status"], "Use the signed latest version (" + language + ")");
            string message = (string)current["message"];
            if (message.Split(new[] { "0.2.0" }, StringSplitOptions.None).Length != 3 || !message.Contains("GitHub"))
                throw new Exception("Current message must show both version numbers and their source (" + language + "): " + message);
        }

        Configure(Feed, Hash(certificate.RawData));
        foreach (string language in new[] { "pl", "en" })
            RequireVersions(Run("check", null, language), "0.1.1", "0.2.0", language, "Update available");

        File.Delete(StatePath());
        Configure(Feed, Hash(certificate.RawData), "0.3.0");
        int requestsBefore = packageRequests;
        foreach (string language in new[] { "pl", "en" })
        {
            var ahead = Run("check", null, language);
            Equal("CURRENT", ahead["status"], "No update offered when the local version is ahead");
            Equal("LR_UPDATE_LOCAL_NEWER", ahead["code"], "Distinguish a newer local version from the latest on GitHub");
            RequireVersions(ahead, "0.3.0", "0.2.0", language, "Local version ahead");
            if (ahead.ContainsKey("release") || !((string)ahead["message"]).Contains(language == "pl" ? "nowsza" : "newer"))
                throw new Exception("A newer local version must be identified without offering a download.");
        }
        Require("Never install a lower release", "LR_UPDATE_DOWNGRADE", () => Run("install", release));
        Equal(requestsBefore, packageRequests, "Never request a lower installer");

        File.WriteAllText(StatePath(), "{\"version\":\"0.2.1\",\"sha256\":\"" + Sha256 + "\"}");
        Require("Reject a previously seen downgrade even when installed is ahead", "LR_UPDATE_DOWNGRADE",
            () => Run("check", null));
        File.Delete(StatePath());

        const string customFeed = "https://gist.githubusercontent.com.example.test/lightroom/latest.p7m";
        Configure(customFeed, Hash(certificate.RawData));
        var custom = PreviewGeneratorUpdate.Run("check", "pl", null, config, local,
            (uri, destination, limit, timeout) => destination.Write(signed, 0, signed.Length));
        if (((string)custom["message"]).Contains("GitHub"))
            throw new Exception("A third-party domain must not be identified as GitHub.");
        Configure(Feed, Hash(certificate.RawData));
    }

    private static void VerifyInstallRules()
    {
        var installerPath = Path.Combine(Path.GetDirectoryName(StatePath()), "downloads",
            "PreviewGenerator-Setup-0.2.0-x64.exe");
        var good = package;
        var release = Sign(Manifest());
        Require("Reject stale approval", "LR_UPDATE_RELEASE_CHANGED", () => Run("install", Sha256));
        Equal(0, packageRequests, "Never fetch a package without approval");
        package = new byte[] { 1 };
        Require("Reject a short package", "LR_UPDATE_DOWNLOAD_SIZE", () => Run("install", release));
        package = new byte[good.Length];
        Require("Reject package hash mismatch", "LR_UPDATE_PACKAGE_HASH", () => Run("install", release));
        File.Delete(StatePath());
        release = Sign(Manifest());
        Require("Reject invalid PE signed with exact hash", "LR_UPDATE_PACKAGE_PE", () => Run("install", release));

        package = good;
        var wrongVersion = Manifest();
        wrongVersion["version"] = "0.3.0";
        wrongVersion["file"] = "PreviewGenerator-Setup-0.3.0-x64.exe";
        release = Sign(wrongVersion);
        Require("Reject a PE with different product version", "LR_UPDATE_PACKAGE_VERSION", () => Run("install", release));
        if (Directory.GetFiles(Path.GetDirectoryName(installerPath)).Length != 0)
            throw new Exception("Rejected packages must leave no files.");

        File.Delete(StatePath());
        release = Sign(Manifest());
        var result = Run("install", release);
        Equal("OK", result["status"], "Save approved installer");
        Equal("LR_UPDATE_DOWNLOADED", result["code"], "Do not launch installers");
        RequireVersions(result, "0.1.1", "0.2.0", "pl", "Downloaded installer");
        Equal(Path.GetDirectoryName(installerPath), result["output"], "Existing download folder contract");
        Equal(Hash(good), Hash(File.ReadAllBytes(installerPath)), "Exact installer bytes");
        Equal("[ZoneTransfer]\r\nZoneId=3\r\n", PreviewGeneratorUpdate.ReadZoneIdentifier(installerPath),
            "Internet zone persists after file rename");
        RequireVersions(Run("install", release, "en"), "0.1.1", "0.2.0", "en", "Downloaded installer");
        Equal("[ZoneTransfer]\r\nZoneId=3\r\n", PreviewGeneratorUpdate.ReadZoneIdentifier(installerPath),
            "Internet zone persists after file replacement");
    }

    private static void VerifyAutomaticUpdateRules()
    {
        string pin = Hash(certificate.RawData);
        File.Delete(StatePath());
        File.WriteAllText(config, Json.Serialize(new {
            installedVersion = "0.1.1", feedUrl = Feed, deliveryMode = "download", automaticPluginUpdate = true,
            manifestSignerSha256 = new[] { pin }, installerSignerSha256 = new string[0]
        }));
        var portable = Manifest();
        Sign(portable);
        Require("Missing signed bundle metadata", "LR_UPDATE_BUNDLE_MISMATCH", () => Run("check", null));
        portable["bundleSha256"] = Hash(package);
        portable["bundleSize"] = package.Length;
        var approval = Sign(portable);
        var available = Run("check", null);
        Equal("LR_UPDATE_AUTO_AVAILABLE", available["code"], "Automatic channel");
        Equal(approval, available["release"], "Approved manifest");
        if (((string)available["message"]).Contains("ręczn")) throw new Exception("Manual setup in auto prompt");
        Require("Reject a stale portable approval", "LR_UPDATE_RELEASE_CHANGED", () => Run("install", Sha256));
        var received = 0;
        Require("No automatic EXE fallback", "LR_UPDATE_BUNDLE_SIGNATURE", () =>
            PreviewGeneratorUpdate.Run("install", "en", approval, config, local, (uri, output, limit, timeout) => {
                if (uri.AbsoluteUri == Feed) output.Write(signed, 0, signed.Length);
                else {
                    Equal(new Uri(new Uri(Feed), "PreviewGenerator-Update-0.2.0.p7m"), uri, "Signed portable location");
                    received++;
                    output.Write(package, 0, package.Length);
                }
            }, (stage, done, total) => {}, () => false));
        Equal(1, received, "Exactly one update package");
    }

    private static void VerifyTransportRules()
    {
        const string prefix = "HTTP/1.1 ";
        const string close = "Connection: close\r\n";
        WithHttpResponse(prefix + "200 OK\r\n" + close + "Content-Length: 3\r\n\r\nabc", uri =>
        {
            using (var received = new MemoryStream())
            {
                PreviewGeneratorUpdate.Receive(uri, received, 3, 3000);
                Equal("abc", Encoding.ASCII.GetString(received.ToArray()), "HTTP exact bytes");
            }
        });
        WithHttpResponse(prefix + "302 Found\r\n" + close + "Location: /asset\r\nContent-Length: 0\r\n\r\n",
            uri => Require("Reject HTTP redirects", "LR_UPDATE_HTTP",
                () => PreviewGeneratorUpdate.Receive(uri, Stream.Null, 3, 500)));
        WithHttpResponse(prefix + "200 OK\r\n" + close + "Content-Length: 4\r\n\r\nabcd",
            uri => Require("Reject oversized Content-Length", "LR_UPDATE_DOWNLOAD_SIZE",
                () => PreviewGeneratorUpdate.Receive(uri, Stream.Null, 3, 3000)));
        WithHttpResponse(prefix + "200 OK\r\n" + close + "Transfer-Encoding: chunked\r\n\r\n4\r\nabcd\r\n0\r\n\r\n",
            uri => Require("Bound size even without Content-Length", "LR_UPDATE_DOWNLOAD_SIZE",
                () => PreviewGeneratorUpdate.Receive(uri, Stream.Null, 3, 3000)));
        WithHttpResponse(prefix + "200 OK\r\n" + close + "Content-Length: 0\r\n\r\n",
            uri => PreviewGeneratorUpdate.Receive(uri, Stream.Null, 3, 3000));
        WithHttpResponse(prefix + "200 OK\r\n" + close + "Content-Length: 1\r\n\r\n",
            uri => Require("Bound download time even when peer stalls", "LR_UPDATE_NETWORK",
                () => PreviewGeneratorUpdate.Receive(uri, Stream.Null, 3, 500)));
    }

    private static void WithHttpResponse(string response, Action<Uri> request)
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        using (var done = new ManualResetEventSlim())
        {
            var origin = new Uri("http://127.0.0.1:" + ((IPEndPoint)listener.LocalEndpoint).Port + "/latest.p7m");
            var peer = Task.Run(() =>
            {
                using (var client = listener.AcceptTcpClient())
                using (var stream = client.GetStream())
                using (var reader = new StreamReader(stream, Encoding.ASCII, false, 1024, true))
                {
                    stream.ReadTimeout = 3000;
                    string line;
                    while (!string.IsNullOrEmpty(line = reader.ReadLine()))
                    {
                        if (line.Length > 8192)
                            throw new Exception("Unexpected local fixture request.");
                    }
                    byte[] data = Encoding.ASCII.GetBytes(response);
                    stream.Write(data, 0, data.Length);
                    if (!done.Wait(4000))
                        throw new Exception("Local fixture request did not complete.");
                }
            });
            try { request(origin); }
            finally
            {
                done.Set();
                listener.Stop();
                peer.GetAwaiter().GetResult();
            }
        }
    }

    private static Dictionary<string, object> Run(string mode, string release, string language = "pl")
    {
        return PreviewGeneratorUpdate.Run(mode, language, release, config, local, Receive);
    }

    private static void Receive(Uri uri, Stream destination, long limit, int timeoutMs)
    {
        bool isManifest = uri.AbsolutePath.EndsWith("/latest.p7m", StringComparison.Ordinal);
        if (isManifest)
        {
            Equal(Feed, uri.AbsoluteUri, "Exact manifest URI");
            Equal(65536L, limit, "Manifest byte limit");
            Equal(12000, timeoutMs, "Manifest deadline");
            destination.Write(signed, 0, signed.Length);
        }
        else
        {
            if (uri != new Uri(new Uri(Feed), "PreviewGenerator-Setup-0.2.0-x64.exe") &&
                uri != new Uri(new Uri(Feed), "PreviewGenerator-Setup-0.3.0-x64.exe"))
                throw new Exception("Unexpected package address.");
            Equal(120000, timeoutMs, "Package deadline");
            packageRequests++;
            destination.Write(package, 0, package.Length);
        }
    }

    private static void Configure(string url, string pin, string installedVersion = "0.1.1")
    {
        File.WriteAllText(config, Json.Serialize(new
        {
            installedVersion = installedVersion, feedUrl = url, deliveryMode = "download",
            manifestSignerSha256 = new[] { pin }, installerSignerSha256 = new string[0]
        }));
    }

    private static Dictionary<string, object> Manifest()
    {
        return new Dictionary<string, object>
        {
            { "schema", 1 }, { "product", "lightroom-preview-generator" }, { "platform", "windows-x64" },
            { "deliveryMode", "download" }, { "version", "0.2.0" },
            { "file", "PreviewGenerator-Setup-0.2.0-x64.exe" }, { "sha256", Hash(package) },
            { "size", package.Length }, { "issued", Timestamp(now.AddMinutes(-1)) },
            { "expires", Timestamp(now.AddDays(1)) },
            { "changes", new { pl = "Poprawiono podgląd.", en = "Improved preview." } }
        };
    }

    private static string Sign(Dictionary<string, object> manifest)
    {
        byte[] content = Encoding.UTF8.GetBytes(Json.Serialize(manifest));
        var cms = new SignedCms(new ContentInfo(content));
        var signer = new CmsSigner(certificate);
        signer.IncludeOption = X509IncludeOption.EndCertOnly;
        signer.DigestAlgorithm = new Oid("2.16.840.1.101.3.4.2.1");
        cms.ComputeSignature(signer, true);
        signed = cms.Encode();
        return Hash(content);
    }

    private static string Hash(byte[] bytes)
    {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
    }

    private static string Timestamp(DateTimeOffset time)
    {
        return time.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
    }

    private static string StatePath()
    {
        return Path.Combine(local, "PreviewGeneratorUpdates", "latest.json");
    }

    private static void Require(string name, string expected, Action operation)
    {
        try
        {
            operation();
        }
        catch (Exception error)
        {
            Equal(expected, error.Message, name);
            return;
        }
        throw new Exception(name + ": expected " + expected);
    }

    private static void Equal(object expected, object actual, string name)
    {
        if (!Equals(expected, actual))
            throw new Exception(name + ": expected '" + expected + "', got '" + actual + "'.");
    }

    private static void RequireVersions(Dictionary<string, object> result, string installed, string latest,
        string language, string context)
    {
        string message = (string)result["message"];
        int installedIndex = message.IndexOf(installed, StringComparison.Ordinal);
        int latestIndex = message.IndexOf(latest, StringComparison.Ordinal);
        if (installedIndex < 0 || latestIndex <= installedIndex || !message.Contains("GitHub"))
            throw new Exception(context + " must show the installed and GitHub versions in order (" + language + "): " + message);
    }
}
