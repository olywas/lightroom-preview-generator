using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;

internal static class TestSetupHost
{
    private const string OldVersion = "1.6.0";
    private const string NewVersion = "1.8.1";
    private const string PluginName = "PreviewGenerator.lrplugin";
    private static readonly string ZeroHash = new string('0', 64);

    public static int Main(string[] args)
    {
        string work = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string root = Path.Combine(work, "fixture-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            TestInspection(root);
            TestHayFoto010(root);
            TestLegacyUpgrade(root, "0.1.1", "1.8.0");
            TestLegacyUpgrade(root, "0.1.2", NewVersion);
            TestLegacyRevalidation(root);
            TestSelection(root);
            TestChangedDestination(root);
            TestInterruptedSelection(root, OldVersion);
            TestInterruptedSelection(root, "0.1.2");
            TestInterruptedSelection(root, "0.1.0");
            TestArchive(root);
            TestFreshWaiting();
            TestCommands(root);
            Console.WriteLine("PASS: setup target, path ownership, recovery, resources, cancellation, busy retry and CLI isolation");
            return 0;
        }
        finally
        {
            // Only our GUID fixture beneath the runner directory is removed.
            Directory.Delete(root, true);
        }
    }

    private static void TestInspection(string root)
    {
        string plugin = Path.Combine(root, "Fresh parent", PluginName);
        Equal("", Call("Inspect", plugin, NewVersion), "missing parent is a fresh destination");
        Equal(false, Directory.Exists(Path.GetDirectoryName(plugin)), "inspection doesn't create the parent");
        Directory.CreateDirectory(plugin);
        File.WriteAllText(Path.Combine(plugin, "photographer.txt"), "preserve");
        Expect("LR_UPDATE_APPLY_OWNER", () => Call("Inspect", plugin, NewVersion));
        Equal("preserve", File.ReadAllText(Path.Combine(plugin, "photographer.txt")), "unowned files remain");
        WritePlugin(plugin, OldVersion);
        Equal(OldVersion, Call("Inspect", plugin, NewVersion), "older manually installed plugin");
        WritePlugin(plugin, NewVersion);
        Equal(NewVersion, Call("Inspect", plugin, NewVersion), "same version can be repaired");
        WritePlugin(plugin, "2.0.0");
        Expect("LR_UPDATE_SETUP_DOWNGRADE", () => Call("Inspect", plugin, NewVersion));
        Expect("LR_UPDATE_SETUP_PATH", () => Call("Inspect", PluginName, NewVersion));
        Expect("LR_UPDATE_SETUP_PATH", () => Call("Inspect", Path.Combine(root, "NUL", PluginName), NewVersion));
        Expect("LR_UPDATE_SETUP_PATH", () => Call("Inspect", Path.Combine(root, "other.lrplugin"), NewVersion));
    }

    private static void TestSelection(string root)
    {
        string preferred = Path.Combine(root, "Custom copy", PluginName);
        string registered = Path.Combine(root, "Registered copy", PluginName);
        string fallback = Path.Combine(root, "Default modules", PluginName);
        string recovery = Path.Combine(root, "Recovery copy", PluginName);
        Directory.CreateDirectory(registered);
        WritePlugin(preferred, OldVersion);
        Equal(preferred, Call("SelectTarget", null, registered, preferred, fallback), "ignore an unowned registry target");
        WritePlugin(registered, "2.0.0");
        Equal(registered, Call("SelectTarget", null, registered, preferred, fallback), "show owned/newer registered target");
        Equal(recovery, Call("SelectTarget", recovery, registered, preferred, fallback), "prefer interrupted installation even while missing");
        Equal(fallback, Call("SelectTarget", null, null, fallback, fallback), "missing preferred hint falls back");
    }

    private static void TestHayFoto010(string root)
    {
        string parent = Path.Combine(root, "Default HayFoto modules");
        string target = Path.Combine(parent, PluginName);
        string legacy = Path.Combine(parent, "HayFoto.lrplugin");
        string state = Path.Combine(root, "Unused HayFoto state");
        Expect("LR_UPDATE_SETUP_LEGACY_MISSING", () => Call("Inspect", legacy, NewVersion));
        WriteHayFoto010(legacy);
        string before = PortableApply.TreeHash(legacy);
        Equal("0.1.0", Call("Inspect", target, NewVersion), "the default folder detects the original HayFoto installation");
        Equal("0.1.0", Call("Inspect", legacy, NewVersion), "the original folder can be selected explicitly");
        Equal(false, Directory.Exists(target), "inspection does not create the new folder");
        string info = Path.Combine(legacy, "Info.lua");
        File.AppendAllText(info, "-- changed original manifest\n");
        Expect("LR_UPDATE_APPLY_VERSION", () => Call("Inspect", target, NewVersion));
        Expect("LR_UPDATE_APPLY_VERSION", () => Call("Inspect", legacy, NewVersion));
        WriteHayFoto010(legacy);
        File.Delete(Path.Combine(legacy, "HayFoto.owner"));
        Expect("LR_UPDATE_APPLY_OWNER", () => Call("Inspect", target, NewVersion));
        Expect("LR_UPDATE_APPLY_OWNER", () => Call("Inspect", legacy, NewVersion));
        WriteHayFoto010(legacy);
        WritePlugin(target, OldVersion);
        Equal(OldVersion, Call("Inspect", target, NewVersion), "an explicit canonical selection takes precedence");
        Expect("LR_UPDATE_SETUP_LEGACY_CONFLICT", () => Call("Inspect", legacy, NewVersion));
        Expect("LR_UPDATE_SETUP_LEGACY_CONFLICT", () => Call("Install", legacy, NewVersion, state, "0.1.0",
            (Action<string, long, long>)((phase, done, total) => {}), (Func<bool>)(() => false), false, null));
        Equal(false, Directory.Exists(state), "a conflict at installation leaves state untouched");
        Equal(before, PortableApply.TreeHash(legacy), "the inspected original is untouched");
        Directory.Delete(target, true);
        File.WriteAllText(target, "foreign destination file");
        Expect("LR_UPDATE_SETUP_LEGACY_CONFLICT", () => Call("Inspect", legacy, NewVersion));
        Equal("foreign destination file", File.ReadAllText(target), "the conflicting file is untouched");
        File.Delete(target);
        Directory.Move(legacy, Path.Combine(parent, "Removed HayFoto fixture"));
        Expect("LR_UPDATE_SETUP_LEGACY_MISSING", () => Call("Install", legacy, NewVersion, state, "0.1.0",
            (Action<string, long, long>)((phase, done, total) => {}), (Func<bool>)(() => false), false, null));
        Equal(false, Directory.Exists(target), "disappearance of the explicitly chosen original cannot start a fresh setup");
    }

    private static void TestArchive(string root)
    {
        var files = new Dictionary<string, string>(StringComparer.Ordinal);
        string expected = Path.Combine(root, "expected");
        foreach (string name in PortableBundle.RequiredPayloadFileNames())
        {
            files.Add(name, "Expected bytes for " + name);
            string path = Path.Combine(expected, name.Replace('/', '\\'));
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.WriteAllText(path, files[name]);
        }
        string stage = Path.Combine(root, ".pg-stage-" + Guid.NewGuid().ToString("N"));
        string treeHash = PortableApply.TreeHash(expected);
        byte[] zip = Zip(files);
        TryExtract(zip, Digest(zip), treeHash, stage, () => false);
        Equal(treeHash, PortableApply.TreeHash(stage), "the extracted tree matches the original path and bytes");
        Expect("LR_UPDATE_SETUP_STORAGE", () => TryExtract(zip, Digest(zip), treeHash, stage, () => false));
        Equal(treeHash, PortableApply.TreeHash(stage), "an existing stage was neither replaced nor removed");

        string rejected = Path.Combine(root, ".pg-stage-" + Guid.NewGuid().ToString("N"));
        Expect("LR_UPDATE_SETUP_HASH", () => TryExtract(zip, ZeroHash, treeHash, rejected, () => false));
        Equal(false, Directory.Exists(rejected), "wrong ZIP digest never creates a stage");
        Expect("LR_UPDATE_SETUP_HASH", () => TryExtract(zip, Digest(zip), ZeroHash, rejected, () => false));
        Equal(false, Directory.Exists(rejected), "wrong tree digest discards the stage");
        int checks = 0;
        Expect("cancelled", () => TryExtract(zip, Digest(zip), treeHash, rejected, () => ++checks > 3));
        Equal(false, Directory.Exists(rejected), "cancelled extraction discards the stage");
        string outside = Path.Combine(rejected, "keep-me.txt");
        bool injected = false;
        using (var stream = new MemoryStream(zip, false))
            Expect("cancelled", () => SetupHost.ExtractPayload(stream, Digest(zip), treeHash, rejected,
                (phase, done, total) => {
                    if (done == 0 || injected) return;
                    File.WriteAllText(outside, "unrelated");
                    injected = true;
                }, () => injected));
        Equal(true, File.Exists(outside), "cancellation must preserve files added by another process");
        File.Delete(outside);
        Directory.Delete(rejected);

        foreach (string name in new[] { "../foreign.txt", "Info.lua:stream", "PreviewGenerator.lrplugin/Info.lua", "info.lua", "bin\\foreign" })
        {
            files.Add(name, "Do not extract");
            byte[] malicious = Zip(files);
            Expect("LR_UPDATE_SETUP_ARCHIVE", () => TryExtract(malicious, Digest(malicious), treeHash, rejected, () => false));
            Equal(false, Directory.Exists(rejected), "unsafe archive never creates a stage");
            files.Remove(name);
        }
    }

    private static void TestChangedDestination(string root)
    {
        string target = Path.Combine(root, "Concurrent install", PluginName);
        string state = Path.Combine(root, "Unused state");
        string shown = (string)Call("Inspect", target, NewVersion);
        WritePlugin(target, OldVersion);
        Expect("LR_UPDATE_SETUP_CHANGED", () => Call("Install", target, NewVersion, state, shown,
            (Action<string, long, long>)((phase, done, total) => {}), (Func<bool>)(() => false), false, null));
        Equal(OldVersion, Call("Inspect", target, NewVersion), "a different install mode requires renewed consent");
        Equal(false, Directory.Exists(state), "a changed destination remains untouched");
    }

    private static void TestLegacyUpgrade(string root, string oldVersion, string newVersion)
    {
        string parent = Path.Combine(root, "Legacy " + oldVersion);
        string target = Path.Combine(parent, PluginName);
        string stage = Path.Combine(parent, ".pg-stage-" + Guid.NewGuid().ToString("N"));
        string state = Path.Combine(parent, "PreviewGeneratorUpdates");
        WriteLegacyPlugin(target, oldVersion);
        string info = Path.Combine(target, "Info.lua");
        string legacyInfo = File.ReadAllText(info);
        Equal(oldVersion, Call("Inspect", target, newVersion), "read legacy version from original Info.lua");
        Expect("LR_UPDATE_APPLY_VERSION", () => PortableApply.ValidateInstalled(target, oldVersion));
        File.Delete(Path.Combine(target, "PreviewGenerator.owner"));
        Expect("LR_UPDATE_APPLY_OWNER", () => Call("Inspect", target, newVersion));
        WriteLegacyPlugin(target, oldVersion);
        File.WriteAllText(info, legacyInfo.Replace("com.previewgenerator.lightroom", "com.somewhere.else"));
        Expect("LR_UPDATE_APPLY_OWNER", () => Call("Inspect", target, newVersion));
        File.WriteAllText(info, legacyInfo + "\n-- changed manifest\n");
        Expect("LR_UPDATE_APPLY_VERSION", () => Call("Inspect", target, newVersion));
        WriteLegacyPlugin(target, oldVersion);
        Expect("LR_UPDATE_SETUP_DOWNGRADE", () => Call("Inspect", target, "0.1.0"));
        string release = Path.Combine(target, "PreviewGeneratorVersion.lua");
        File.WriteAllText(release, "return '2.0.0'\n");
        Expect("LR_UPDATE_APPLY_VERSION", () => Call("Inspect", target, newVersion));
        File.Delete(release);
        File.WriteAllText(Path.Combine(target, "photographer.txt"), "preserve");
        string previousHash = PortableApply.TreeHash(target);
        WritePlugin(stage, newVersion);
        File.WriteAllText(Path.Combine(stage, "Uninstall-PreviewGenerator.exe"), "fixture");
        Directory.CreateDirectory(state);
        var job = new PortableApply.Job
        {
            pluginRoot = target, stage = stage, oldVersion = oldVersion, version = newVersion,
            expectedTreeHash = PortableApply.TreeHash(stage)
        };
        bool updated = false;
        PortableApply.ApplyVisibleCore(job, state, (phase, done, total) => {}, () => false, () => false,
            (path, version) => { Equal(target, path, "registered path"); Equal(newVersion, version, "registered version"); updated = true; },
            @"Local\PreviewGenerator-Setup-Test-" + Guid.NewGuid().ToString("N"), Directory.Move, 3000);
        Equal(true, updated, "upgrade reaches the registry callback");
        Equal(newVersion, Call("Inspect", target, newVersion), "the new payload passes modern validation");
        Equal(job.expectedTreeHash, PortableApply.TreeHash(target), "installed payload matches its digest");
        string backup = Directory.GetDirectories(parent, "*.previous")[0];
        Equal(previousHash, PortableApply.TreeHash(backup), "the backup preserves the entire legacy tree");
    }

    private static void TestLegacyRevalidation(string root)
    {
        string parent = Path.Combine(root, "Legacy changes while waiting");
        string target = Path.Combine(parent, PluginName);
        string stage = Path.Combine(parent, ".pg-stage-" + Guid.NewGuid().ToString("N"));
        string state = Path.Combine(parent, "PreviewGeneratorUpdates");
        WriteLegacyPlugin(target, "0.1.1");
        WritePlugin(stage, NewVersion);
        File.WriteAllText(Path.Combine(stage, "Uninstall-PreviewGenerator.exe"), "fixture");
        Directory.CreateDirectory(state);
        var job = new PortableApply.Job
        {
            pluginRoot = target, stage = stage, oldVersion = "0.1.1", version = NewVersion,
            expectedTreeHash = PortableApply.TreeHash(stage)
        };
        Expect("LR_UPDATE_APPLY_VERSION", () => PortableApply.ApplyVisibleCore(job, state,
            (name, done, total) => { if (name == "waiting") WriteLegacyPlugin(target, "0.1.2"); }, () => false, () => false,
            (path, version) => { throw new Exception("A changed installation must not be registered."); },
            @"Local\PreviewGenerator-Setup-Test-" + Guid.NewGuid().ToString("N"),
            (path, destination) => { throw new Exception("A changed installation must not be moved."); }, 3000));
        Equal("0.1.2", Call("Inspect", target, NewVersion), "the replacement old version remains untouched");
        Equal(0, Directory.GetDirectories(parent, "*.previous").Length, "no backup was taken before rejection");
    }

    private static void TestInterruptedSelection(string root, string oldVersion)
    {
        string parent = Path.Combine(root, "Interrupted " + oldVersion);
        string target = Path.Combine(parent, PluginName);
        string state = Path.Combine(parent, "Updates");
        string stage = Path.Combine(parent, ".pg-stage-" + Guid.NewGuid().ToString("N"));
        string mutex = @"Local\PreviewGenerator-Setup-Test-" + Guid.NewGuid().ToString("N");
        string original = oldVersion == "0.1.0" ? Path.Combine(parent, "HayFoto.lrplugin") : target;
        if (oldVersion == "0.1.0") WriteHayFoto010(original);
        else if (oldVersion == OldVersion) WritePlugin(target, oldVersion);
        else WriteLegacyPlugin(target, oldVersion);
        WritePlugin(stage, NewVersion);
        File.WriteAllText(Path.Combine(original, "photographer.txt"), "preserve");
        File.WriteAllText(Path.Combine(stage, "Uninstall-PreviewGenerator.exe"), "fixture");
        Directory.CreateDirectory(state);
        var job = new PortableApply.Job
        {
            pluginRoot = target, stage = stage, oldVersion = oldVersion, version = NewVersion,
            expectedTreeHash = PortableApply.TreeHash(stage)
        };
        Expect("LR_UPDATE_APPLY_ROLLBACK", () => PortableApply.ApplyVisibleCore(job, state,
            (phase, done, total) => {}, () => false, () => false, (path, version) => {}, mutex,
            (source, destination) => {
                if (source != original) throw new IOException("Fixture interrupts update and rollback.");
                Directory.Move(source, destination);
            }, 3000));
        Equal(false, Directory.Exists(target), "the interrupted plugin is absent");
        Equal(oldVersion, Call("InspectSelected", target, NewVersion, state), "installer recognizes the absent interrupted folder");
        Equal(oldVersion, Call("InspectSelected", original, NewVersion, state), "retry can use the original selection before recovery");
        Equal(false, Directory.Exists(target), "inspection leaves recovery pending for approval");
        string different = Path.Combine(root, "Other", PluginName);
        Expect("LR_UPDATE_APPLY_ROLLBACK", () => Call("InspectSelected", different, NewVersion, state));
        Equal("recovered:" + oldVersion, PortableApply.RecoverOnly(state, (phase, done, total) => {},
            () => false, (path, version) => {}, mutex), "recovery restores the version before the interrupted swap");
        Equal(oldVersion, Call("InspectSelected", target, NewVersion, state), "installer can resume normal upgrade");
        Equal("preserve", File.ReadAllText(Path.Combine(original, "photographer.txt")), "recovery restores the user's file");
    }

    private static void TestFreshWaiting()
    {
        var phases = new List<string>();
        int polls = 0;
        int calls = 0;
        bool validated = false;
        Action<string, long, long> report = (stage, done, total) => phases.Add(stage);
        Call("WaitAndInstall", (Func<bool>)(() => polls++ == 0),
            (Func<int>)(() => ++calls == 1 ? 6 : calls == 2 ? 11 : 0),
            (Action)(() => validated = true), report, (Func<bool>)(() => false), 6000, false);
        Equal(3, calls, "engine busy/mutex exits retry automatically");
        Equal(true, validated, "engine success triggers validation");
        Equal("waiting,setup,waiting,setup,waiting,setup,validated", string.Join(",", phases), "fresh progress");
        calls = 0;
        Expect("cancelled", () => Call("WaitAndInstall", (Func<bool>)(() => true),
            (Func<int>)(() => ++calls), (Action)(() => {}), report, (Func<bool>)(() => true), 6000, false));
        Equal(0, calls, "cancellation while waiting never starts the engine");
        Expect("LR_UPDATE_SETUP_PRESET", () => Call("WaitAndInstall", (Func<bool>)(() => false),
            (Func<int>)(() => 13), (Action)(() => {}), report, (Func<bool>)(() => false), 6000, false));
        Expect("LR_UPDATE_SETUP_PRESET_RETAINED", () => Call("WaitAndInstall", (Func<bool>)(() => false),
            (Func<int>)(() => 14), (Action)(() => {}), report, (Func<bool>)(() => false), 6000, false));
        phases.Clear();
        validated = false;
        Call("WaitAndInstall", (Func<bool>)(() => false), (Func<int>)(() => 15),
            (Action)(() => validated = true), report, (Func<bool>)(() => false), 6000, false);
        Equal(true, validated, "preset conflict still verifies the installed plug-in");
        Equal("waiting,setup,validated,presetConflict", string.Join(",", phases), "validated then a nonfatal preset warning");
    }

    private static void TestCommands(string root)
    {
        string scratch = Path.Combine(root, "Sandbox with spaces");
        string target = Path.Combine(scratch, "Custom  modules", PluginName);
        string real = Path.Combine(root, "Actual AppData");
        Directory.CreateDirectory(scratch);
        Equal(target, Call("IsolatedTarget", "/S /ISOLATED /D=" + target, scratch, scratch, real), "spaces in the final NSIS /D");
        Equal(target, Call("IsolatedTarget", "/S /ISOLATED /FRESH /D=" + target, scratch, scratch, real), "isolated fresh guard");
        Equal(target, Call("IsolatedTarget", "/S /ISOLATED /COMPLETE /D=" + target, scratch, scratch, real), "isolated registration test");
        Equal(null, Call("IsolatedTarget", "/S /ISOLATED", scratch, scratch, real), "requires an explicit /D");
        Equal(null, Call("IsolatedTarget", "/S /ISOLATED /D=" + target, scratch, root, real), "current directory must match sandbox");
        Equal(null, Call("IsolatedTarget", "/S /ISOLATED /D=" + Path.Combine(root, PluginName), scratch, scratch, real), "sandbox containment");
        Equal(null, Call("IsolatedTarget", "/S /ISOLATED /D=" + target, scratch, scratch, root), "actual AppData is never a sandbox");
        Equal(null, Call("IsolatedTarget", "/S /ISOLATED /D=" + Path.Combine(scratch, "Adobe", "Lightroom", "Modules", PluginName), scratch, scratch, real),
            "isolated invocation won't target a standard Adobe folder");
    }

    private static void WritePlugin(string plugin, string version)
    {
        Directory.CreateDirectory(plugin);
        string[] number = version.Split('.');
        File.WriteAllText(Path.Combine(plugin, "PreviewGenerator.owner"), "com.previewgenerator.lightroom/1");
        File.WriteAllText(Path.Combine(plugin, "PreviewGeneratorVersion.lua"), "return '" + version + "'\n");
        File.WriteAllText(Path.Combine(plugin, "Info.lua"),
            "{ version = { major = " + number[0] + ", minor = " + number[1] + ", revision = " + number[2] +
            ", build = 0 },\n LrToolkitIdentifier = 'com.previewgenerator.lightroom',\n }");
    }

    private static void WriteLegacyPlugin(string plugin, string version)
    {
        Directory.CreateDirectory(plugin);
        File.WriteAllText(Path.Combine(plugin, "PreviewGenerator.owner"), "com.previewgenerator.lightroom/1");
        // Info.lua from the 0.1.1/0.1.2 build, including the toolkit and the inline VERSION declaration.
        File.WriteAllText(Path.Combine(plugin, "Info.lua"),
            "return {\n" +
            "    LrSdkVersion = 15.0,\n" +
            "    LrSdkMinimumVersion = 15.0,\n" +
            "    LrToolkitIdentifier = 'com.previewgenerator.lightroom',\n" +
            "    LrPluginName = 'Preview Generator',\n" +
            "    VERSION = { major = 0, minor = 1, revision = " + version.Split('.')[2] + ", build = 0 },\n" +
            "    LrLibraryMenuItems = {\n" +
            "        { title = LOC '$$$/PreviewGenerator/Menu/Generate=Preview Generator – Generate previews', file = 'GeneratePreviews.lua' },\n" +
            "        { title = LOC '$$$/PreviewGenerator/Menu/Check=Preview Generator – Check for updates', file = 'CheckUpdates.lua' },\n" +
            "    },\n" +
            "}\n");
    }

    private static void WriteHayFoto010(string plugin)
    {
        Directory.CreateDirectory(plugin);
        File.WriteAllText(Path.Combine(plugin, "HayFoto.owner"), "pl.hayfoto.lightroom.previews/1");
        File.WriteAllText(Path.Combine(plugin, "Info.lua"),
            "return {\n" +
            "    LrSdkVersion = 15.0,\n" +
            "    LrSdkMinimumVersion = 15.0,\n" +
            "    LrToolkitIdentifier = 'pl.hayfoto.lightroom.previews',\n" +
            "    LrPluginName = 'HayFoto',\n" +
            "    VERSION = { major = 0, minor = 1, revision = 0, build = 0 },\n" +
            "    LrLibraryMenuItems = {\n" +
            "        { title = LOC '$$$/HayFoto/Menu/Generate=HayFoto – Generate previews', file = 'GeneratePreviews.lua' },\n" +
            "        { title = LOC '$$$/HayFoto/Menu/Check=HayFoto – Check for updates', file = 'CheckUpdates.lua' },\n" +
            "    },\n" +
            "}\n");
    }

    private static byte[] Zip(Dictionary<string, string> files)
    {
        using (var buffer = new MemoryStream())
        {
            using (var archive = new ZipArchive(buffer, ZipArchiveMode.Create, true))
                foreach (var file in files)
                    using (var entry = archive.CreateEntry(file.Key).Open())
                    {
                        byte[] bytes = Encoding.UTF8.GetBytes(file.Value);
                        entry.Write(bytes, 0, bytes.Length);
                    }
            return buffer.ToArray();
        }
    }

    private static string Digest(byte[] bytes)
    {
        using (var hash = SHA256.Create())
            return BitConverter.ToString(hash.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
    }

    private static void TryExtract(byte[] zip, string hash, string treeHash, string stage, Func<bool> cancel)
    {
        using (var source = new MemoryStream(zip, false))
            Call("ExtractPayload", source, hash, treeHash, stage, (Action<string, long, long>)((name, done, total) => {}), cancel);
    }

    private static object Call(string method, params object[] args)
    {
        var host = Assembly.GetExecutingAssembly().GetType("SetupHost");
        if (host == null)
            throw new InvalidOperationException("SetupHost must implement installer behavior.");
        MethodInfo entry = host.GetMethod(method, BindingFlags.Static | BindingFlags.NonPublic);
        if (entry == null)
            throw new InvalidOperationException("SetupHost entry point missing: " + method);
        try { return entry.Invoke(null, args); }
        catch (TargetInvocationException error) { throw error.InnerException; }
    }

    private static void Expect(string code, Action action)
    {
        try { action(); }
        catch (OperationCanceledException) { Equal(code, "cancelled", "cancellation result"); return; }
        catch (InvalidOperationException failure) { Equal(code, failure.Message, "failure code"); return; }
        throw new InvalidOperationException("Expected " + code);
    }

    private static void Equal(object expected, object actual, string reason)
    {
        if (!Equals(expected, actual))
            throw new InvalidOperationException(reason + ": expected " + expected + ", got " + actual);
    }
}
