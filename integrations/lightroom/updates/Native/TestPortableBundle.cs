using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Security.Cryptography.Pkcs;
using System.Text;

[assembly: AssemblyProduct("Preview Generator")]
[assembly: AssemblyInformationalVersion("1.6.1")]
[assembly: AssemblyFileVersion("1.6.1.0")]

internal static class TestPortableBundle
{
    private const string Version = "1.6.1";
    private const string Feed = "https://updates.example.test/lightroom/latest.p7m";
    private const string Owner = "PreviewGenerator.owner";
    private const string Channel = "bin/updates/Release.json";
    private const string Preset = "ExportPresets/Oryginały RAW + WebP.lrtemplate";
    private const string SourceLicense = "bin/codec/licencje/LibRaw-0.24.0.zip";
    private const string FutureModule = "PreviewGeneratorExportFormat.lua";
    private const string Uninstaller = "Uninstall-PreviewGenerator.exe";
    private const string FormatError = "LR_UPDATE_BUNDLE_FORMAT";
    private const string MismatchError = "LR_UPDATE_BUNDLE_MISMATCH";
    private const string StorageError = "LR_UPDATE_STORAGE";
    private static readonly string InstallerHash = new string('a', 64);
    private static readonly string Pin = new string('b', 64);
    private static readonly string OtherPin = new string('c', 64);
    private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);

    private static int Main(string[] args)
    {
        string work = Path.GetFullPath(args[0]);
        if (args.Length == 3 && args[1] == "fixture")
        {
            WriteFixture(work, args[2]);
            return 0;
        }
        if (args.Length == 5 && args[1] == "signed")
        {
            var cms = new SignedCms();
            cms.Decode(File.ReadAllBytes(args[2]));
            cms.CheckSignature(true);
            Require(!cms.Detached && cms.ContentInfo.ContentType.Value == "1.2.840.113549.1.7.1" &&
                cms.SignerInfos.Count == 1 && cms.SignerInfos[0].DigestAlgorithm.Value == "2.16.840.1.101.3.4.2.1" &&
                Hash(cms.SignerInfos[0].Certificate.RawData) == args[3], "CMS metadata or signer differs");
            var zip = cms.ContentInfo.Content;
            var checksum = PortableBundle.Extract(zip, NewStage(work), Version, args[4], Feed, new[] { args[3] });
            Console.WriteLine(checksum);
            return 0;
        }
        if (args.Length != 1)
            throw new ArgumentException("Supply a test work directory.");

        var files = Contents(Pin, OtherPin);
        files.Add(SourceLicense, Bytes("source archive fixture"));
        files.Add(FutureModule, Bytes("return {}"));
        string stage = NewStage(work);
        string checksumExpected = Hash(Bytes(String.Concat(files.OrderBy(f => f.Key, StringComparer.Ordinal)
            .Select(f => Hash(f.Value) + "  " + f.Key + "\n"))));
        byte[] zipFixture = Zip(files);
        string checksumActual = PortableBundle.Extract(zipFixture, stage, Version, InstallerHash, Feed, new[] { OtherPin, Pin });
        Require(checksumActual == checksumExpected, "The extracted tree hash differs");
        Require(checksumActual == PortableBundle.Validate(zipFixture, Version, InstallerHash, Feed, new[] { Pin }),
            "A signed package must be able to keep the current pin and add another one");
        Require(Directory.GetFiles(stage, "*", SearchOption.AllDirectories).Length == files.Count, "Wrong number of extracted files");
        foreach (var file in files)
            Require(File.ReadAllBytes(Path.Combine(stage, file.Key)).SequenceEqual(file.Value), "Incorrect bytes for " + file.Key);
        Require(!File.Exists(Path.Combine(stage, "update.json")), "Metadata file leaked into the plug-in");

        var expectations = new[] { Pin, OtherPin };
        byte[] wrongSize = Zip(files);
        ChangeLength(wrongSize, "LICENSES.txt");
        ExpectFailure(work, wrongSize, FormatError, expectations);
        ExpectFailure(work, Bytes("invalid zip"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "../PreviewGenerator.owner"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "bin\\updates\\Release.json"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "Info.lua:stream"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "info.lua"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "Info.lua"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "PreviewGeneratorEXPORTFORMAT.lua"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "PreviewGeneratorPersonal.json"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "PreviewGeneratorExtra.exe"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "bin/codec/licencje/LibRaw-0.22.3.zip"), FormatError, expectations);
        ExpectFailure(work, Zip(files, "bin/codec/licencje/LibRaw-notes.zip"), FormatError, expectations);

        files.Remove(SourceLicense);
        ExpectFailure(work, Zip(files, infoAttributes: unchecked((int)0xA0000000)), FormatError, expectations);
        ExpectFailure(work, Zip(files, metadata: Metadata().Replace("\"schema\":1", "\"schema\":1,\"schema\":1")), FormatError, expectations);
        ExpectFailure(work, Zip(files, metadata: Metadata().Replace("\"schema\":1", "\"schema\":1,\"s\\u0063hema\":1")), FormatError, expectations);
        ExpectFailure(work, Zip(files, metadata: Metadata().Replace(InstallerHash, OtherPin)), MismatchError, expectations);
        ExpectFailure(work, Zip(files, metadata: Metadata().Replace(Version, "1.6.2")), MismatchError, expectations);
        ExpectFailure(work, Zip(files), MismatchError, new[] { Pin, InstallerHash });
        ExpectFailure(work, Zip(files), MismatchError, new[] { Pin, Pin });
        ExpectFailure(work, Zip(files), MismatchError, expectations, "https://elsewhere.example.test/lightroom/latest.p7m");
        files[Channel] = Bytes(Release(OtherPin));
        ExpectFailure(work, Zip(files), MismatchError, new[] { Pin });
        files[Channel] = Bytes(Release(Pin, OtherPin).Replace("\"automaticPluginUpdate\":true", "\"automaticPluginUpdate\":false"));
        ExpectFailure(work, Zip(files), MismatchError, expectations);
        files[Channel] = Bytes(Release(Pin, OtherPin));
        files[Owner] = Bytes("foreign.owner/1");
        ExpectFailure(work, Zip(files), FormatError, expectations);
        files[Owner] = Bytes("com.previewgenerator.lightroom/1");
        files["PreviewGeneratorVersion.lua"] = Bytes("return '1.6.0'");
        ExpectFailure(work, Zip(files), MismatchError, expectations);
        files["PreviewGeneratorVersion.lua"] = Bytes("return '" + Version + "'");
        files.Remove(Uninstaller);
        ExpectFailure(work, Zip(files), FormatError, expectations);

        string preexisting = NewStage(work);
        Directory.CreateDirectory(preexisting);
        string sentinel = Path.Combine(preexisting, "do not remove.txt");
        File.WriteAllText(sentinel, "keep this");
        ExpectCode(() => PortableBundle.Extract(zipFixture, preexisting, Version, InstallerHash, Feed, expectations), StorageError);
        Require(File.ReadAllText(sentinel) == "keep this" && Directory.GetFileSystemEntries(preexisting).Length == 1,
            "The pre-existing staging directory changed");
        Console.WriteLine("Portable bundle tests passed.");
        return 0;
    }

    private static Dictionary<string, byte[]> Contents(params string[] pins)
    {
        // Keep this independent of the validator so removing an owned file from validation fails the fixture.
        var names = new[]
        {
            "CheckUpdates.lua", "GeneratePreviews.lua", "LICENSES.txt", "OpenDiagnostics.lua",
            "PreviewGeneratorCatalog.lua", "PreviewGeneratorDiagnostics.lua", "PreviewGeneratorDialog.lua",
            "PreviewGeneratorExport.lua", "PreviewGeneratorExportPanel.lua", "PreviewGeneratorStrings.lua",
            "PreviewGeneratorWorker.lua", "TranslatedStrings_pl.txt", Uninstaller,
            "bin/PreviewGeneratorWorker.exe", "bin/updates/PreviewGeneratorUpdate.exe",
            "bin/codec/libraw.dll", "bin/codec/msvcp140.dll", "bin/codec/vcruntime140.dll", "bin/codec/vcruntime140_1.dll",
            "bin/codec/licencje/Kodek.txt", "bin/codec/licencje/LibRaw-COPYRIGHT.txt",
            "bin/codec/licencje/LibRaw-LICENSE.CDDL.txt", Preset
        };
        var files = names.ToDictionary(n => n, n => Bytes("Test content for " + n));
        files.Add(Owner, Bytes("com.previewgenerator.lightroom/1"));
        files.Add(Channel, Bytes(Release(pins)));
        files.Add("PreviewGeneratorVersion.lua", Bytes("return '" + Version + "'\n"));
        files.Add("Info.lua", Bytes("local version = { major = 1, minor = 6, revision = 1, build = 0 }\n"));
        return files;
    }

    private static string Metadata()
    {
        return "{\"schema\":1,\"product\":\"lightroom-preview-generator\",\"platform\":\"windows-x64\",\"version\":\"" + Version +
            "\",\"installerSha256\":\"" + InstallerHash + "\"}";
    }

    private static string Release(params string[] pins)
    {
        return "{\"installedVersion\":\"" + Version + "\",\"deliveryMode\":\"download\",\"feedUrl\":\"" + Feed +
            "\",\"manifestSignerSha256\":[" + String.Join(",", pins.Select(p => "\"" + p + "\"")) +
            "],\"installerSignerSha256\":[],\"automaticPluginUpdate\":true}";
    }

    private static byte[] Zip(Dictionary<string, byte[]> files, string extra = null, int infoAttributes = 0, string metadata = null)
    {
        using (var buffer = new MemoryStream())
        {
            using (var archive = new ZipArchive(buffer, ZipArchiveMode.Create, true, Utf8))
            {
                AddEntry(archive, "update.json", Bytes(metadata ?? Metadata()));
                foreach (var file in files)
                {
                    var entry = AddEntry(archive, file.Key, file.Value);
                    if (file.Key == "Info.lua")
                        entry.ExternalAttributes = infoAttributes;
                }
                if (extra != null)
                    AddEntry(archive, extra, Bytes("extra"));
            }
            return buffer.ToArray();
        }
    }

    private static ZipArchiveEntry AddEntry(ZipArchive archive, string name, byte[] bytes)
    {
        var entry = archive.CreateEntry(name);
        using (var content = entry.Open())
            content.Write(bytes, 0, bytes.Length);
        return entry;
    }

    private static void ChangeLength(byte[] zip, string name)
    {
        // Change just the declared length of a late file, which should cause cleanup after earlier files were written.
        byte[] expected = Bytes(name);
        for (int i = 0; i + 46 + expected.Length < zip.Length; i++)
        {
            if (BitConverter.ToUInt32(zip, i) == 0x02014b50 && zip.Skip(i + 46).Take(expected.Length).SequenceEqual(expected))
            {
                byte[] wrongSize = BitConverter.GetBytes(BitConverter.ToUInt32(zip, i + 24) + 1);
                wrongSize.CopyTo(zip, i + 24);
                return;
            }
        }
        throw new InvalidOperationException("Unable to locate the test ZIP record.");
    }

    private static void WriteFixture(string work, string pin)
    {
        string root = Path.Combine(work, "PreviewGenerator.lrplugin");
        var files = Contents(pin, OtherPin);
        files.Add(FutureModule, Bytes("return {}"));
        files.Add(SourceLicense, Bytes("source archive fixture"));
        foreach (var file in files)
        {
            string path = Path.Combine(root, file.Key);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            if (file.Key == Uninstaller)
                File.Copy(Assembly.GetExecutingAssembly().Location, path);
            else
                File.WriteAllBytes(path, file.Value);
        }
        File.Copy(Assembly.GetExecutingAssembly().Location, Path.Combine(work, "PreviewGenerator-Setup-" + Version + "-x64.exe"));
    }

    private static string NewStage(string work)
    {
        return Path.Combine(work, ".pg-stage-" + Guid.NewGuid().ToString("N"));
    }

    private static void ExpectFailure(string work, byte[] zip, string code, string[] pins, string feed = Feed)
    {
        string stage = NewStage(work);
        ExpectCode(() => PortableBundle.Extract(zip, stage, Version, InstallerHash, feed, pins), code);
        Require(!Directory.Exists(stage) && !File.Exists(stage), "Rejected ZIP left a stage behind");
    }

    private static void ExpectCode(Action action, string code)
    {
        try { action(); }
        catch (InvalidOperationException failure)
        {
            Require(failure.Message == code, "Expected " + code + ", got " + failure);
            return;
        }
        throw new InvalidOperationException("Expected failure " + code);
    }

    private static string Hash(byte[] bytes)
    {
        using (var hash = SHA256.Create())
            return String.Concat(hash.ComputeHash(bytes).Select(b => b.ToString("x2")));
    }

    private static byte[] Bytes(string value)
    {
        return Utf8.GetBytes(value);
    }

    private static void Require(bool passed, string message)
    {
        if (!passed)
            throw new InvalidOperationException(message);
    }
}
