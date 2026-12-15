// Smoke test of the actual resources in a finished Windows setup executable.
// TestSetupPackage.exe setup.exe old-plugin-dir new-plugin-dir [expected-preferred-path]
// All operations use an owned fixture. Never call setup Main or the fresh-install path.
using System;
using System.IO;
using System.Diagnostics;
using System.Collections.Generic;
using System.Reflection;

internal static class TestSetupPackage
{
    static object Call(Type t, string method, params object[] args)
    {
        try { return t.GetMethod(method, BindingFlags.NonPublic | BindingFlags.Static).Invoke(null, args); }
        catch (TargetInvocationException e) { throw e.InnerException; }
    }

    static void Check(bool success, string reason)
    {
        if (!success) throw new Exception(reason);
    }

    static void SetProperty(object instance, string name, string value)
    {
        instance.GetType().GetProperty(name, BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance)
            .SetValue(instance, value);
    }

    static void Main(string[] args)
    {
        if (args.Length == 1 && args[0] == "--busy-fixture")
        {
            System.Threading.Thread.Sleep(3000);
            return;
        }
        Check(args.Length == 3 || args.Length == 4,
            "Usage: TestSetupPackage.exe setup.exe old-plugin-dir new-plugin-dir [expected-preferred-path]");
        var program = Assembly.Load(File.ReadAllBytes(args[0]));
        Check(!(bool)Call(program.GetType("PortableApply", true),
            "IsBusyForSetup"), "Skip the isolated test while Lightroom or the generator is running.");
        string previous = Path.GetFullPath(args[1]).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        string stage = Path.GetFullPath(args[2]);
        var setup = program.GetType("SetupHost", true);
        var apply = program.GetType("PortableApply", true);
        Func<string, string> hash = path => (string)Call(apply, "TreeHash", path);
        string version = (string)Call(setup, "TextResource", "version.txt", false, 32);
        string preferred = (string)Call(setup, "PreferredTarget");
        Check(args.Length == 4 ? preferred == Path.GetFullPath(args[3]) : preferred == null, "Wrong setup audience");
        Check(hash(stage) == (string)Call(setup, "HashResource", "tree.sha256"), "Embedded tree");
        string scratch = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "setup-" + Guid.NewGuid().ToString("N"));
        string target = Path.Combine(scratch, "PreviewGenerator.lrplugin");
        bool originalHayFoto = String.Equals(Path.GetFileName(previous), "HayFoto.lrplugin", StringComparison.OrdinalIgnoreCase);
        string selected = originalHayFoto ? Path.Combine(scratch, "HayFoto.lrplugin") : target;
        string state = Path.Combine(scratch, "PreviewGeneratorUpdates");
        Directory.CreateDirectory(selected);
        string before = hash(previous);
        foreach (var file in Directory.GetFiles(previous, "*", SearchOption.AllDirectories))
        {
            string dest = Path.Combine(selected, file.Substring(previous.Length + 1));
            Directory.CreateDirectory(Path.GetDirectoryName(dest));
            File.Copy(file, dest);
        }
        Check(hash(selected) == before, "Previous fixture");
        string old = (string)Call(setup, "Inspect", target, version);
        Check(!String.IsNullOrEmpty(old) && old != version, "Expected existing older version");
        if (originalHayFoto)
            Check(old == "0.1.0" && (string)Call(setup, "Inspect", selected, version) == "0.1.0",
                "Original HayFoto must be detected automatically and when selected explicitly");
        bool stop = false, dry = true;
        bool interrupt = false;
        var phases = new List<string>();
        var timer = Stopwatch.StartNew();
        Process busy = null;
        bool waitedForProcess = false;
        Action<string,long,long> report = (phase,done,total) => {
            if (!phases.Contains(phase)) phases.Add(phase);
            if (busy != null && phase == "waiting" && !busy.HasExited)
                waitedForProcess = hash(selected) == before;
            if (busy != null && phase == "apply") Check(busy.HasExited, "Early swap");
            if (dry && phase == "extract" && done > 0) stop = true;
        };
        Func<bool> cancel = () => stop || timer.ElapsedMilliseconds > 30000;
        string mutex = @"Local\PreviewGenerator-Setup-Test-" + Guid.NewGuid().ToString("N");
        int registrations = 0;
        Action<string, string, string, string, string, string, Action<string, long, long>, Func<bool>> isolatedApply =
            (plugin, payload, oldVersion, newVersion, expectedHash, directory, notify, stopApply) =>
            {
                Check(plugin == target && directory == state, "Setup passed a destination outside the fixture");
                object job = Activator.CreateInstance(apply.GetNestedType("Job", BindingFlags.NonPublic));
                SetProperty(job, "pluginRoot", plugin);
                SetProperty(job, "stage", payload);
                SetProperty(job, "oldVersion", oldVersion);
                SetProperty(job, "version", newVersion);
                SetProperty(job, "expectedTreeHash", expectedHash);
                Action<string, string> register = (path, release) =>
                {
                    Check(path == target && release == version, "Wrong registration after swap");
                    registrations++;
                };
                Call(apply, "ApplyVisibleCore", job, directory, notify, stopApply,
                    (Func<bool>)(() => (bool)Call(apply, "IsBusyForSetup")), register, mutex,
                    (Action<string, string>)((source, destination) => {
                        if (interrupt && source != selected)
                            throw new IOException("Fixture blocks the staged move and immediate rollback.");
                        Directory.Move(source, destination);
                    }), 30000);
            };
        Action<string, string> run = (path, expected) => {
            Check(!String.IsNullOrEmpty(expected), "Forbid fresh setup");
            Check((string)Call(setup, "Install", path, version, state, expected, report, cancel, false, isolatedApply) == version,
                "Setup outcome");
        };
        try { run(target, old); throw new Exception("Cancellation ignored"); }
        catch (OperationCanceledException) { }
        Check(hash(selected) == before && (!originalHayFoto || !Directory.Exists(target)) &&
            Directory.GetDirectories(scratch, ".pg-stage-*").Length == 0 && registrations == 0,
            "Cancelled install left changes");
        dry = stop = false;
        phases.Clear();
        if (originalHayFoto || old == "0.1.1")
        {
            interrupt = true;
            try { run(selected, old); throw new Exception("Lost the interrupted update."); }
            catch (InvalidOperationException failure) { Check(failure.Message == "LR_UPDATE_APPLY_ROLLBACK", failure.Message); }
            Check(!Directory.Exists(target) && !Directory.Exists(selected), "Fixture interrupted in the wrong phase");
            Check((string)Call(setup, "InspectSelected", selected, version, state) == old, "Resume using the old path");
            Check((string)Call(setup, "InspectSelected", target, version, state) == old, "Resume using the default path");
            Check((string)Call(apply, "RecoverOnly", state, report, (Func<bool>)(() => false),
                (Action<string, string>)((p, v) => { throw new Exception("Do not register while undoing"); }), mutex)
                == "recovered:" + old, "Recovery of original installation");
            Check(hash(selected) == before && registrations == 0, "Original tree did not match after recovery");
            interrupt = false;
            Console.WriteLine("PASS {0} resume after interrupted rename, recover original path and bytes", old);
        }
        // Short-lived test-only process on the local machine. Never control a user's application.
        string dummy = Path.Combine(scratch, "Lightroom.exe");
        File.Copy(Assembly.GetExecutingAssembly().Location, dummy);
        using (busy = Process.Start(new ProcessStartInfo(dummy, "--busy-fixture") {
            WindowStyle = ProcessWindowStyle.Hidden, UseShellExecute = false, CreateNoWindow = true }))
        {
            run(selected, old);
            Check(waitedForProcess && busy.HasExited, "Setup did not wait for the fixture to close");
        }
        busy = null;
        Check(hash(target) == hash(stage), "Installed tree");
        Check(!originalHayFoto || !Directory.Exists(selected), "The old HayFoto name remains active");
        string[] backups = Directory.GetDirectories(scratch, "*.previous");
        Check(backups.Length == 1 && hash(backups[0]) == before, "Missing or changed backup");
        foreach (string required in new [] { "verify", "extract", "apply", "validated" })
            Check(phases.Contains(required), "No progress event " + required);
        run(target, version);
        Check(registrations == 2, "Update and repair must register only the verified result");
        Check(hash(target) == hash(stage) && hash(previous) == before && hash(backups[0]) == before, "Repair");
        Console.WriteLine("PASS {0} -> {1}, cancel, automatic resume, old backup, {2} files, repair, phases {3}",
            old, version, Directory.GetFiles(stage, "*", SearchOption.AllDirectories).Length, String.Join(",", phases));
    }
}
