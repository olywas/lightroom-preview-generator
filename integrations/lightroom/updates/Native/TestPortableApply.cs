using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

internal static class TestPortableApply
{
    private const string OldVersion = "1.5.0";
    private const string NewVersion = "1.6.0";
    private const string LegacyVersion = "0.1.0";
    private const string LegacyUpgradeVersion = "1.8.3";
    private static readonly string Executable = Assembly.GetEntryAssembly().Location;

    private sealed class Fixture
    {
        public readonly string Root;
        public readonly string State;
        public readonly string Plugin;
        public readonly string Stage;
        public readonly string Launcher;
        public string Legacy { get { return Path.Combine(Root, "HayFoto.lrplugin"); } }
        public string Busy { get { return Path.Combine(State, "fake-lightroom-open"); } }

        public Fixture(string parent)
        {
            Root = Path.Combine(parent, Guid.NewGuid().ToString("N").Substring(0, 10));
            State = Path.Combine(Root, "state");
            Plugin = Path.Combine(Root, "PreviewGenerator.lrplugin");
            Stage = Path.Combine(Root, ".pg-stage-" + Guid.NewGuid().ToString("N"));
            Launcher = Path.Combine(Plugin, @"bin\updates\PreviewGeneratorUpdate.exe");
            Directory.CreateDirectory(State);
            WritePlugin(Plugin, OldVersion);
            WritePlugin(Stage, NewVersion);
            Directory.CreateDirectory(Path.GetDirectoryName(Launcher));
            File.Copy(Executable, Launcher);
            File.WriteAllText(Path.Combine(Plugin, "custom.txt"), "preserve in the backup");
            File.WriteAllText(Path.Combine(Stage, "Uninstall-PreviewGenerator.exe"), "simulated new uninstaller");
        }

        public void Queue()
        {
            QueueFixture(State, Launcher, false);
        }

        public void AddLegacy(string original = null)
        {
            Directory.CreateDirectory(Legacy);
            if (original != null)
            {
                foreach (string directory in Directory.GetDirectories(original, "*", SearchOption.AllDirectories))
                    Directory.CreateDirectory(Path.Combine(Legacy, directory.Substring(original.Length + 1)));
                foreach (string file in Directory.GetFiles(original, "*", SearchOption.AllDirectories))
                    File.Copy(file, Path.Combine(Legacy, file.Substring(original.Length + 1)));
            }
            else
            {
                File.WriteAllText(Path.Combine(Legacy, "HayFoto.owner"), "pl.hayfoto.lightroom.previews/1");
                File.WriteAllText(Path.Combine(Legacy, "Info.lua"), string.Join("\r\n", new[] {
                    "return {",
                    "    LrSdkVersion = 15.0,",
                    "    LrSdkMinimumVersion = 15.0,",
                    "    LrToolkitIdentifier = 'pl.hayfoto.lightroom.previews',",
                    "    LrPluginName = 'HayFoto',",
                    "    VERSION = { major = 0, minor = 1, revision = 0, build = 0 },",
                    "    LrLibraryMenuItems = {",
                    "        { title = LOC '$$$/HayFoto/Menu/Generate=HayFoto \u2013 Generate previews', file = 'GeneratePreviews.lua' },",
                    "        { title = LOC '$$$/HayFoto/Menu/Check=HayFoto \u2013 Check for updates', file = 'CheckUpdates.lua' },",
                    "    },",
                    "}", "" }), new UTF8Encoding(true));
            }
            Directory.CreateDirectory(Path.Combine(Legacy, "custom-empty"));
            File.WriteAllText(Path.Combine(Legacy, "custom.txt"), "preserve the complete original");
        }

        public void SelectLegacy(string original = null)
        {
            Directory.Delete(Plugin, true);
            AddLegacy(original);
            WritePlugin(Stage, LegacyUpgradeVersion);
        }
    }

    public static int Main(string[] args)
    {
        if (args.Length != 0 && args[0] == "-ApplyPending")
        {
            string state = Path.GetDirectoryName(Executable);
            return PortableApply.RunScheduled(args, state,
                () => File.Exists(Path.Combine(state, "fake-lightroom-open")),
                (path, version) =>
                {
                    if (File.Exists(Path.Combine(state, "fail-registry")))
                        throw new IOException("Synthetic registry failure.");
                    File.WriteAllText(Path.Combine(state, "fake-display-version"), version);
                },
                TestMutex(state), (source, destination) => MoveFixture(state, source, destination),
                File.Exists(Path.Combine(state, "short-timeout")) ? 1000 : 24 * 60 * 60 * 1000);
        }
        if (args.Length == 2 && args[0] == "-QueueFixture")
        {
            QueueFixture(args[1], Executable, true);
            Console.WriteLine("queued");
            return 0;
        }
        if (args.Length == 2 && args[0] == "-RejectReparse")
        {
            ExpectCode("LR_UPDATE_APPLY_PATH", () => PortableApply.TreeHash(args[1]));
            Console.WriteLine("Reparse point rejected.");
            return 0;
        }
        if (args.Length == 2 && args[0] == "-ApplyVisibleFixture")
        {
            string state = args[1];
            PortableApply.ApplyVisibleCore(FixtureJob(state), state,
                (phase, _, __) => { if (phase == "waiting") CrashFixture(state, "crash-waiting"); },
                () => false, () => false, (p, v) => {
                    if (File.Exists(Path.Combine(state, "fail-registry"))) throw new IOException("Synthetic registry failure.");
                }, TestMutex(state),
                (source, destination) => MoveFixture(state, source, destination), 3000);
            return 0;
        }
        if (args.Length != 0 && (args.Length != 2 || args[0] != "-LegacyOriginal"))
            return 2;

        string workspace = Path.Combine(Path.GetDirectoryName(Executable), "apply-test-" + Guid.NewGuid().ToString("N").Substring(0, 10));
        Directory.CreateDirectory(workspace);
        try
        {
            TestLegacyModifiedTarget(workspace, false);
            TestLegacyModifiedTarget(workspace, true);
            TestLegacyInterruptedRollback(workspace, 3);
            TestLegacyInterruptedRollback(workspace, 4);
            TestLegacyInterruptedRollback(workspace, 5);
            TestLegacyUpgrade(workspace, args.Length == 2 ? Path.GetFullPath(args[1]).TrimEnd('\\') : null);
            TestLegacyCoexistence(workspace);
            TestLegacyTargetFileRefusal(workspace);
            TestRejectedLegacy(workspace, "HayFoto.owner", "LR_UPDATE_APPLY_OWNER");
            TestRejectedLegacy(workspace, "Info.lua", "LR_UPDATE_APPLY_VERSION");
            TestLegacyCancellation(workspace);
            TestLegacyBackupMoveFailure(workspace);
            TestLegacyChangedBackup(workspace, false);
            TestLegacyChangedBackup(workspace, true);
            TestLegacyRestore(workspace, false);
            TestLegacyRestore(workspace, true);
            TestLegacyInterruptedBeforeRename(workspace);
            TestLegacyInterruptedRollback(workspace);
            TestInterruptedSwap(workspace, true, true, true);
            TestInterruptedSwap(workspace, false, true, true, 4);
            TestTreeHash(workspace);
            TestSetupRepair(workspace);
            TestWaitingAndSwap(workspace);
            TestSetupMutex(workspace);
            TestTimeout(workspace);
            TestRollback(workspace, "fail-swap", "LR_UPDATE_APPLY_SWAP");
            TestRollback(workspace, "fail-registry", "LR_UPDATE_APPLY_REGISTRY");
            TestRejectedStage(workspace, false);
            TestRejectedStage(workspace, true);
            TestUnownedInstallation(workspace);
            TestInterruptedStatus(workspace);
            TestInterruptedSwap(workspace, true);
            TestInterruptedSwap(workspace, false);
            TestVisibleWaitAndSwap(workspace);
            TestVisibleCancellation(workspace, "waiting");
            TestVisibleCancellation(workspace, "apply");
            TestVisibleCancellationAfterProcessReopens(workspace);
            TestVisibleBusy(workspace);
            TestVisibleRollback(workspace, false);
            TestVisibleRollback(workspace, true);
            TestVisibleInvalidDirectory();
            TestVisibleInterruptedWaiting(workspace);
            TestInterruptedSwap(workspace, true, true);
            TestInterruptedSwap(workspace, false, true);
            Console.WriteLine("Portable apply tests passed.");
            return 0;
        }
        catch (Exception problem)
        {
            Console.Error.WriteLine(problem);
            Console.Error.WriteLine("Fixture retained at " + workspace);
            return 1;
        }
    }

    private static void QueueFixture(string state, string executable, bool waitForParent)
    {
        PortableApply.QueueCore(FixtureJob(state), state, executable, waitForParent);
    }

    private static PortableApply.Job FixtureJob(string state)
    {
        string fixture = Path.GetDirectoryName(state);
        string stage = Directory.GetDirectories(fixture, ".pg-stage-*")[0];
        string target = Path.Combine(fixture, "PreviewGenerator.lrplugin");
        bool legacy = !Directory.Exists(target) && Directory.Exists(Path.Combine(fixture, "HayFoto.lrplugin"));
        return new PortableApply.Job
        {
            pluginRoot = target, stage = stage,
            oldVersion = legacy ? LegacyVersion : OldVersion, version = legacy ? LegacyUpgradeVersion : NewVersion,
            expectedTreeHash = PortableApply.TreeHash(stage)
        };
    }

    private static void MoveFixture(string state, string source, string destination)
    {
        string name = Path.GetFileName(source);
        bool oldTree = destination.EndsWith(".previous", StringComparison.Ordinal);
        if (File.Exists(Path.Combine(state, "fail-swap")) &&
            name.StartsWith(".pg-stage-", StringComparison.Ordinal))
            throw new IOException("Synthetic swap failure.");
        if (oldTree)
            CrashFixture(state, "crash-before-first-move");
        if (Path.GetFileName(destination).StartsWith(".pg-stage-", StringComparison.Ordinal))
            CrashFixture(state, "crash-before-rollback");
        Directory.Move(source, destination);
        CrashFixture(state, oldTree ? "crash-first-move" : "crash-second-move");
    }

    private static void CrashFixture(string state, string flag)
    {
        if (File.Exists(Path.Combine(state, flag)))
        {
            using (var process = Process.GetCurrentProcess())
                File.WriteAllText(Path.Combine(state, "crash-observed"), process.Id.ToString(CultureInfo.InvariantCulture));
            Environment.Exit(91);
        }
    }

    private static void ApplyVisible(Fixture fixture, Action<string, long, long> report, Func<bool> cancel,
        Func<bool> busy, Action<string, string> registry, Action<string, string> move)
    {
        PortableApply.ApplyVisibleCore(FixtureJob(fixture.State), fixture.State, report, cancel, busy, registry,
            TestMutex(fixture.State), move, 3000);
    }

    private static void TestLegacyUpgrade(string workspace, string original)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy(original);
        Require(PortableApply.SetupPreviousVersion(fixture.Plugin) == LegacyVersion,
            "Inspection did not identify original legacy release.");
        string previous = PortableApply.TreeHash(fixture.Legacy);
        string expected = PortableApply.TreeHash(fixture.Stage);
        ApplyVisible(fixture, null, null, () => false, (p, v) =>
            Require(p == fixture.Plugin && v == LegacyUpgradeVersion, "Wrong registration after legacy upgrade."),
            Directory.Move);
        Require(InstalledVersion(fixture) == LegacyUpgradeVersion && PortableApply.TreeHash(fixture.Plugin) == expected,
            "The selected payload was not installed at the canonical path.");
        string backup = Directory.GetDirectories(fixture.Root, "*.previous")[0];
        Require(!Directory.Exists(fixture.Legacy) && PortableApply.TreeHash(backup) == previous &&
            Directory.Exists(Path.Combine(backup, "custom-empty")), "The backup lost part of the original tree.");
        CheckCompletedBackup(fixture, backup);
        CheckVisibleCleanup(fixture);
    }

    private static void TestLegacyCoexistence(string workspace)
    {
        var fixture = new Fixture(workspace);
        fixture.AddLegacy();
        Require(PortableApply.SetupPreviousVersion(fixture.Plugin) == OldVersion,
            "Inspection preferred the legacy sibling over the canonical installation.");
        string legacy = PortableApply.TreeHash(fixture.Legacy);
        var job = FixtureJob(fixture.State);
        job.oldVersion = LegacyVersion;
        ExpectCode("LR_UPDATE_APPLY_VERSION", () => PortableApply.ApplyVisibleCore(job, fixture.State,
            null, null, () => false, (p, v) => { }, TestMutex(fixture.State), Directory.Move, 3000));
        Require(InstalledVersion(fixture) == OldVersion && Directory.Exists(fixture.Stage),
            "A legacy job touched the explicitly preferred canonical installation.");
        ApplyVisible(fixture, null, null, () => false, (p, v) => { }, Directory.Move);
        Require(InstalledVersion(fixture) == NewVersion && PortableApply.TreeHash(fixture.Legacy) == legacy,
            "A canonical update changed or removed the neighboring legacy installation.");
    }

    private static void CheckCompletedBackup(Fixture fixture, string backup)
    {
        Func<string, string, string> completed = (path, version) =>
            PortableApply.CompletedBackupDirectory(fixture.State, path, version);
        Require(completed(fixture.Legacy, LegacyUpgradeVersion) == backup &&
            completed(fixture.Plugin, LegacyUpgradeVersion) == backup, "Backup lookup did not support both legacy and canonical inputs.");
        Require(completed(fixture.Plugin, LegacyVersion) == null, "Lookup accepted the wrong version.");
        string other = Path.Combine(fixture.Root, "other");
        WritePlugin(Path.Combine(other, "PreviewGenerator.lrplugin"), LegacyUpgradeVersion);
        Directory.CreateDirectory(Path.Combine(other, Path.GetFileName(backup)));
        Require(completed(Path.Combine(other, "PreviewGenerator.lrplugin"), LegacyUpgradeVersion) == null,
            "Lookup accepted an unrelated target with the same version and backup name.");
        Directory.Move(backup, backup + ".moved");
        Require(completed(fixture.Plugin, LegacyUpgradeVersion) == null, "Lookup accepted a missing backup.");
        Directory.Move(backup + ".moved", backup);
    }

    private static void TestLegacyTargetFileRefusal(string workspace)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        File.WriteAllText(fixture.Plugin, "pre-existing file at the target");
        string previous = PortableApply.TreeHash(fixture.Legacy);
        ExpectCode("LR_UPDATE_APPLY_PATH", () =>
            ApplyVisible(fixture, null, null, () => false, (p, v) => { }, Directory.Move));
        Require(File.ReadAllText(fixture.Plugin) == "pre-existing file at the target" &&
            PortableApply.TreeHash(fixture.Legacy) == previous && Directory.Exists(fixture.Stage),
            "The destination collision damaged existing data.");
    }

    private static void TestRejectedLegacy(string workspace, string file, string code)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        File.AppendAllText(Path.Combine(fixture.Legacy, file), "modified");
        string previous = PortableApply.TreeHash(fixture.Legacy);
        ExpectCode(code, () => ApplyVisible(fixture, null, null, () => false, (p, v) => { }, Directory.Move));
        Require(PortableApply.TreeHash(fixture.Legacy) == previous && !Directory.Exists(fixture.Plugin) &&
            Directory.Exists(fixture.Stage) && Directory.GetDirectories(fixture.Root, "*.previous").Length == 0,
            "An unverified legacy tree was touched.");
    }

    private static void TestLegacyCancellation(string workspace)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        string previous = PortableApply.TreeHash(fixture.Legacy);
        bool applying = false;
        try
        {
            ApplyVisible(fixture, (phase, a, b) => applying = phase == "apply", () => applying,
                () => false, (p, v) => { }, Directory.Move);
            throw new Exception("A cancelled legacy update was installed.");
        }
        catch (OperationCanceledException) { }
        Require(!Directory.Exists(fixture.Stage) && Directory.GetDirectories(fixture.Root, "*.previous").Length == 0,
            "Cancellation left a stage or created a backup.");
        CheckLegacyRestored(fixture, previous);
    }

    private static void TestLegacyBackupMoveFailure(string workspace)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        string previous = PortableApply.TreeHash(fixture.Legacy);
        ExpectCode("LR_UPDATE_APPLY_SWAP", () => ApplyVisible(fixture, null, null,
            () => false, (p, v) => { }, (source, destination) => {
                Require(source == fixture.Legacy, "The update attempted promotion without a backup.");
                throw new IOException("Synthetic failure creating the backup.");
            }));
        Require(Directory.GetDirectories(fixture.Root, "*.previous").Length == 0, "An incomplete backup was retained.");
        CheckLegacyRestored(fixture, previous);
    }

    private static void TestLegacyChangedBackup(string workspace, bool missingDirectory)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        ExpectCode("LR_UPDATE_APPLY_ROLLBACK", () => ApplyVisible(fixture, null, null,
            () => false, (p, v) => { }, (source, destination) => {
                Require(source == fixture.Legacy, "The update attempted promotion or restore with a damaged backup.");
                Directory.Move(source, destination);
                if (missingDirectory)
                    Directory.Delete(Path.Combine(destination, "custom-empty"));
                else
                    File.WriteAllText(Path.Combine(destination, "custom.txt"), "changed during rename");
            }));
        string backup = Directory.GetDirectories(fixture.Root, "*.previous")[0];
        Require(!Directory.Exists(fixture.Plugin) && Directory.Exists(fixture.Stage) &&
            (missingDirectory ? !Directory.Exists(Path.Combine(backup, "custom-empty")) :
                File.ReadAllText(Path.Combine(backup, "custom.txt")) == "changed during rename"), "An invalid backup was consumed.");
        ExpectCode("LR_UPDATE_APPLY_ROLLBACK", () => PortableApply.RecoverOnly(fixture.State,
            (s, n, t) => { }, () => false, (p, v) => { }, TestMutex(fixture.State)));
        if (missingDirectory)
            Directory.CreateDirectory(Path.Combine(backup, "custom-empty"));
        else
            File.WriteAllText(Path.Combine(backup, "custom.txt"), "preserve the complete original");
        Require(PortableApply.RecoverOnly(fixture.State, (s, n, t) => { }, () => false, (p, v) => { },
            TestMutex(fixture.State)) == "recovered:" + LegacyVersion, "The repaired backup could not be restored.");
    }

    private static void TestLegacyRestore(string workspace, bool blockRecovery)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        string previous = PortableApply.TreeHash(fixture.Legacy);
        ExpectCode(blockRecovery ? "LR_UPDATE_APPLY_ROLLBACK" : "LR_UPDATE_APPLY_SWAP", () =>
            ApplyVisible(fixture, null, null, () => false, (p, v) => { }, (source, destination) => {
                if (source == fixture.Stage || blockRecovery && source.EndsWith(".previous", StringComparison.Ordinal))
                    throw new IOException("Synthetic failure in legacy swap.");
                Directory.Move(source, destination);
            }));
        if (blockRecovery)
        {
            string oldVersion;
            Require(PortableApply.RecoveryTarget(fixture.State, out oldVersion) == fixture.Plugin && oldVersion == LegacyVersion,
                "The journal lost the canonical target or the actual previous version.");
            Require(PortableApply.RecoverOnly(fixture.State, (s, n, t) => { }, () => false, (p, v) => { },
                TestMutex(fixture.State)) == "recovered:" + LegacyVersion, "Recovery did not report the restored legacy version.");
        }
        CheckLegacyRestored(fixture, previous);
    }

    private static void TestLegacyInterruptedBeforeRename(string workspace)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        string previous = PortableApply.TreeHash(fixture.Legacy);
        File.WriteAllText(Path.Combine(fixture.State, "crash-before-first-move"), "");
        CrashVisible(fixture);
        Require(PortableApply.RecoverOnly(fixture.State, (s, n, t) => { }, () => false, (p, v) => { },
            TestMutex(fixture.State)) == "recovered:" + LegacyVersion, "Recovery expected a backup that was never created.");
        CheckLegacyRestored(fixture, previous);
    }

    private static void TestLegacyInterruptedRollback(string workspace, int reopenAt = 0)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        string previous = PortableApply.TreeHash(fixture.Legacy);
        File.WriteAllText(Path.Combine(fixture.State, "fail-registry"), "");
        File.WriteAllText(Path.Combine(fixture.State, "crash-before-rollback"), "");
        CrashVisible(fixture);
        Require(InstalledVersion(fixture) == LegacyUpgradeVersion, "The fixture did not stop with the promoted target.");
        int checks = 0, waits = 0;
        Action<string, string> registry = (p, v) => { throw new Exception("Rollback attempted to register the new tree."); };
        string recovered = reopenAt == 0 ? PortableApply.RecoverOnly(fixture.State, (s, n, t) => { }, () => false,
            registry, TestMutex(fixture.State)) : PortableApply.WaitAndRecover(fixture.State,
            (s, n, t) => { if (s == "waiting") waits++; }, () => false, false, () => ++checks == reopenAt,
            registry, TestMutex(fixture.State));
        Require(recovered == "recovered:" + LegacyVersion, "Recovery abandoned the already-started rollback.");
        Require(reopenAt == 0 || checks > reopenAt && waits == 2, "Late Lightroom reopening did not return recovery to waiting.");
        CheckLegacyRestored(fixture, previous);
    }

    private static void TestLegacyModifiedTarget(string workspace, bool emptyDirectory)
    {
        var fixture = new Fixture(workspace);
        fixture.SelectLegacy();
        string previous = PortableApply.TreeHash(fixture.Legacy);
        string added = Path.Combine(fixture.Plugin, "other-process.txt");
        ExpectCode("LR_UPDATE_APPLY_ROLLBACK", () => ApplyVisible(fixture, null, null, () => false,
            (p, v) => { throw new Exception("The altered target must never be registered."); },
            (source, destination) => {
                Directory.Move(source, destination);
                if (source == fixture.Stage)
                {
                    if (emptyDirectory)
                        Directory.CreateDirectory(added);
                    else
                        File.WriteAllText(added, "content created by another process");
                }
            }));
        string backup = Directory.GetDirectories(fixture.Root, "*.previous")[0];
        string oldVersion;
        Require(PortableApply.RecoveryTarget(fixture.State, out oldVersion) == fixture.Plugin && oldVersion == LegacyVersion,
            "An altered target lost the recovery journal.");
        ExpectCode("LR_UPDATE_APPLY_ROLLBACK", () => PortableApply.RecoverOnly(fixture.State, (s, n, t) => { },
            () => false, (p, v) => { }, TestMutex(fixture.State)));
        Require(!Directory.Exists(fixture.Stage) && !Directory.Exists(fixture.Legacy) &&
            (emptyDirectory ? Directory.Exists(added) : File.ReadAllText(added) == "content created by another process") &&
            PortableApply.TreeHash(backup) == previous,
            "Rollback moved or destroyed the altered target or its verified backup.");
        Require(File.ReadAllText(Path.Combine(fixture.State, "apply.log")).Contains("LR_UPDATE_APPLY_ROLLBACK"),
            "The protected rollback did not record its failure.");
        if (emptyDirectory)
            Directory.Delete(added);
        else
            File.Delete(added);
        Require(PortableApply.RecoverOnly(fixture.State, (s, n, t) => { }, () => false,
            (p, v) => { throw new Exception("Rollback attempted to register the altered target."); },
            TestMutex(fixture.State)) == "recovered:" + LegacyVersion, "The verified backup could not be restored after the conflict was cleared.");
        CheckLegacyRestored(fixture, previous);
    }

    private static void CheckLegacyRestored(Fixture fixture, string hash)
    {
        Require(!Directory.Exists(fixture.Plugin) && PortableApply.TreeHash(fixture.Legacy) == hash &&
            Directory.Exists(Path.Combine(fixture.Legacy, "custom-empty")) && !Directory.Exists(fixture.Stage),
            "The original tree was not preserved under its original name.");
        CheckVisibleCleanup(fixture);
    }

    private static void TestVisibleWaitAndSwap(string workspace)
    {
        var fixture = new Fixture(workspace);
        var phases = new List<string>();
        int checks = 0;
        int thread = Thread.CurrentThread.ManagedThreadId;
        string version = null;
        ApplyVisible(fixture, (phase, current, total) =>
        {
            Require(Thread.CurrentThread.ManagedThreadId == thread && current == 0 && total == 0,
                "The phase was not reported synchronously as indeterminate progress.");
            phases.Add(phase);
            Require(InstalledVersion(fixture) == OldVersion, "Progress was reported after the swap.");
        }, () => false, () => ++checks == 1, (p, v) => { version = v; }, Directory.Move);
        Require(string.Join(",", phases) == "waiting,apply" && checks >= 4, "Expected to wait before applying.");
        var installed = WaitFor(fixture, "INSTALLED");
        Require(InstalledVersion(fixture) == NewVersion && version == NewVersion,
            "The visible apply did not install and register the new version.");
        Require(File.Exists(Path.Combine(fixture.Root, (string)installed["backup"], "custom.txt")),
            "The visible apply did not back up the original plugin.");
        Require(!Directory.Exists(fixture.Stage), "The staged files were not moved.");
        CheckVisibleCleanup(fixture);
    }

    private static void TestVisibleCancellation(string workspace, string cancelAt)
    {
        var fixture = new Fixture(workspace);
        string phase = null;
        try
        {
            ApplyVisible(fixture, (name, _, __) => { phase = name; }, () => phase == cancelAt,
                () => cancelAt == "waiting", (p, v) => { throw new Exception("Unexpected registry write."); },
                (source, destination) => { throw new Exception("Unexpected swap after cancellation."); });
            throw new Exception("The visible apply did not cancel.");
        }
        catch (OperationCanceledException) { }
        var status = WaitFor(fixture, "CANCELLED");
        Require((string)status["code"] == "LR_UPDATE_APPLY_CANCELLED", "The cancellation has the wrong code.");
        Require(InstalledVersion(fixture) == OldVersion && !Directory.Exists(fixture.Stage),
            "Cancellation modified the installation or left the verified stage behind.");
        CheckVisibleCleanup(fixture);
    }

    private static void TestVisibleCancellationAfterProcessReopens(string workspace)
    {
        var fixture = new Fixture(workspace);
        bool applyStarted = false;
        try
        {
            ApplyVisible(fixture, (phase, _, __) =>
            {
                if (phase == "apply")
                    applyStarted = true;
                if (phase == "waiting" && applyStarted)
                    throw new OperationCanceledException();
            }, () => false, () => !Directory.Exists(fixture.Plugin), (p, v) =>
            {
                throw new Exception("Unexpected registry write after Lightroom reopened.");
            }, Directory.Move);
            throw new Exception("The update did not cancel after Lightroom reopened.");
        }
        catch (OperationCanceledException) { }
        Require(Equals(WaitFor(fixture, "CANCELLED")["code"], "LR_UPDATE_APPLY_CANCELLED") &&
            InstalledVersion(fixture) == OldVersion && !Directory.Exists(fixture.Stage),
            "The original tree was not restored before cancellation.");
        CheckVisibleCleanup(fixture);
    }

    private static void TestVisibleBusy(string workspace)
    {
        var fixture = new Fixture(workspace);
        File.WriteAllText(fixture.Busy, "");
        fixture.Queue();
        var previous = WaitFor(fixture, "WAITING");
        try
        {
            ExpectCode("LR_UPDATE_APPLY_BUSY", () =>
                ApplyVisible(fixture, null, null, () => false, (p, v) => { }, Directory.Move));
            Require(Equals(WaitFor(fixture, "WAITING")["id"], previous["id"]) && Directory.Exists(fixture.Stage),
                "The visible apply displaced the existing job.");
        }
        finally { File.Delete(fixture.Busy); }
        WaitFor(fixture, "INSTALLED");
    }

    private static void TestVisibleRollback(string workspace, bool blockRecovery)
    {
        var fixture = new Fixture(workspace);
        var phases = new List<string>();
        string code = blockRecovery ? "LR_UPDATE_APPLY_ROLLBACK" : "LR_UPDATE_APPLY_SWAP";
        try
        {
            ApplyVisible(fixture, (phase, _, __) => phases.Add(phase), () => false, () => false, (p, v) => { },
                (source, destination) =>
                {
                    if (source == fixture.Stage || blockRecovery && source.EndsWith(".previous"))
                        throw new IOException("Synthetic move failure.");
                    Directory.Move(source, destination);
                });
            throw new Exception("The broken swap was reported as installed.");
        }
        catch (InvalidOperationException failure)
        {
            Require(failure.Message == code && Equals(failure.Data["restored"], true) == !blockRecovery,
                "The visible apply reported the wrong recovery result. " + failure);
            Require(Equals(failure.Data["preserveStage"], true) == blockRecovery,
                "The caller was not told whether the stage is still needed for recovery.");
            var status = PortableApply.ReadApplyStatus(fixture.State, () => true, (p, v) => { }, TestMutex(fixture.State));
            Require(Equals(status["id"], failure.Data["id"]) && Equals(status["code"], code),
                "The exception and status disagree.");
            Require(status.ContainsKey("descriptor") == blockRecovery, "The journal has the wrong recovery state.");
        }
        Require(string.Join(",", phases) == "waiting,apply,rollback", "The UI was not informed of the rollback.");
        if (blockRecovery)
        {
            var repaired = PortableApply.ReadApplyStatus(fixture.State, () => false, (p, v) => { }, TestMutex(fixture.State));
            Require(Equals(repaired["code"], "LR_UPDATE_APPLY_INTERRUPTED") && !repaired.ContainsKey("descriptor"),
                "Reading the status did not finish the pending restore.");
        }
        Require(InstalledVersion(fixture) == OldVersion &&
            File.Exists(Path.Combine(fixture.Plugin, "custom.txt")) && !Directory.Exists(fixture.Stage),
            "Rollback did not restore the original tree and clean up.");
        CheckVisibleCleanup(fixture);
    }

    private static void CheckVisibleCleanup(Fixture fixture)
    {
        Require(Directory.GetFiles(fixture.State, "apply-runner-*").Length == 0 &&
            Directory.GetFiles(fixture.State, "apply-start-*").Length == 0 &&
            Directory.GetFiles(fixture.State, "apply-job-*").Length == 0, "The visible apply left worker files behind.");
    }

    private static void TestVisibleInvalidDirectory()
    {
        try
        {
            PortableApply.ApplyVisible(null, null, OldVersion, NewVersion, null, null, null, null);
            throw new Exception("The missing status directory was accepted.");
        }
        catch (InvalidOperationException failure)
        {
            string id = failure.Data["id"] as string;
            Require(failure.Message == "LR_UPDATE_APPLY_PATH" && id != null && id.Length == 32,
                "The visible error for an invalid path lacks a code or occurrence id.");
        }
    }

    private static void CrashVisible(Fixture fixture)
    {
        using (var child = Process.Start(new ProcessStartInfo
        {
            FileName = Executable, WorkingDirectory = fixture.Root, Arguments = "-ApplyVisibleFixture \"" + fixture.State + "\"",
            UseShellExecute = false, CreateNoWindow = true
        }))
            Require(child.WaitForExit(10000) && child.ExitCode == 91, "The visible fixture did not stop at the simulated crash.");
    }

    private static void TestVisibleInterruptedWaiting(string workspace)
    {
        var fixture = new Fixture(workspace);
        File.WriteAllText(Path.Combine(fixture.State, "crash-waiting"), "");
        CrashVisible(fixture);
        var status = PortableApply.ReadApplyStatus(fixture.State, () => true, (p, v) => { }, TestMutex(fixture.State));
        Require(Equals(status["code"], "LR_UPDATE_APPLY_INTERRUPTED") && !status.ContainsKey("descriptor") &&
            InstalledVersion(fixture) == OldVersion && !Directory.Exists(fixture.Stage), "An interrupted wait was not cleaned up.");
        CheckVisibleCleanup(fixture);
    }

    private static void TestSetupRepair(string workspace)
    {
        var fixture = new Fixture(workspace);
        string previous;
        Require(PortableApply.RecoveryTarget(fixture.State, out previous) == null, "False recovery target.");
        var job = FixtureJob(fixture.State);
        PortableApply.ValidateInstalled(job.pluginRoot, OldVersion);
        WritePlugin(job.stage, OldVersion);
        job.version = OldVersion;
        job.expectedTreeHash = PortableApply.TreeHash(job.stage);
        PortableApply.ApplyVisibleCore(job, fixture.State, (s,n,t) => {}, () => false, () => false,
            (p,v) => {}, TestMutex(fixture.State), Directory.Move, 3000);
        Require(PortableApply.TreeHash(job.pluginRoot) == job.expectedTreeHash &&
            Directory.GetDirectories(fixture.Root, "*.previous").Length == 1, "Repair did not keep a backup.");
    }

    private static void TestTreeHash(string workspace)
    {
        string path = Path.Combine(workspace, "hash");
        Directory.CreateDirectory(Path.Combine(path, "presets"));
        File.WriteAllText(Path.Combine(path, "Z.txt"), "abc");
        File.WriteAllText(Path.Combine(path, "presets", "ł.txt"), "");
        const string listing = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  Z.txt\n" +
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  presets/ł.txt\n";
        using (var hash = SHA256.Create())
        {
            string expected = BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(listing))).Replace("-", "").ToLowerInvariant();
            Require(PortableApply.TreeHash(path) == expected, "Tree hash wire format did not match.");
        }
    }

    private static void TestWaitingAndSwap(string workspace)
    {
        var fixture = new Fixture(workspace);
        File.WriteAllText(fixture.Busy, "");
        using (var launcher = Process.Start(new ProcessStartInfo
        {
            FileName = fixture.Launcher, WorkingDirectory = fixture.Root,
            Arguments = "-QueueFixture \"" + fixture.State + "\"",
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true
        }))
        {
            var stdout = launcher.StandardOutput.ReadToEndAsync();
            var stderr = launcher.StandardError.ReadToEndAsync();
            Require(launcher.WaitForExit(15000) && launcher.ExitCode == 0,
                "The launcher failed. " + (stderr.IsCompleted ? stderr.Result : ""));
            Require(stdout.Wait(2000) && stdout.Result.Trim() == "queued" && stderr.Wait(2000) && stderr.Result == "",
                "The background helper kept an inherited protocol pipe open.");
        }

        var waiting = WaitFor(fixture, "WAITING");
        Require(InstalledVersion(fixture) == OldVersion, "Plugin was changed while Lightroom was open.");
        ExpectCode("LR_UPDATE_APPLY_BUSY", fixture.Queue);
        Require((string)WaitFor(fixture, "WAITING")["id"] == (string)waiting["id"], "Concurrent click changed the pending job.");

        File.Delete(fixture.Busy);
        var installed = WaitFor(fixture, "INSTALLED");
        Require(InstalledVersion(fixture) == NewVersion, "New plugin was not installed.");
        Require(File.ReadAllText(Path.Combine(fixture.State, "fake-display-version")) == NewVersion,
            "The registry adapter did not receive the new version.");
        Require(!Directory.Exists(fixture.Stage), "Verified stage was not moved.");
        string backup = Path.Combine(fixture.Root, (string)installed["backup"]);
        Require(File.Exists(Path.Combine(backup, "custom.txt")), "Previous copy lost a custom file.");
        Require(File.ReadAllText(Path.Combine(backup, "PreviewGeneratorVersion.lua")).Contains(OldVersion),
            "Previous copy has the wrong version.");
        WaitForLog(fixture, "LR_UPDATE_APPLY_INSTALLED");
    }

    private static void TestSetupMutex(string workspace)
    {
        var fixture = new Fixture(workspace);
        using (var setup = new Mutex(false, TestMutex(fixture.State)))
        {
            fixture.Queue();
            Thread.Sleep(1000);
            WaitFor(fixture, "WAITING");
            Require(InstalledVersion(fixture) == OldVersion, "Plugin was swapped during setup.");
        }
        WaitFor(fixture, "INSTALLED");
    }

    private static void TestRollback(string workspace, string fail, string code)
    {
        var fixture = new Fixture(workspace);
        File.WriteAllText(Path.Combine(fixture.State, fail), "");
        fixture.Queue();
        CheckOriginal(fixture, code);
    }

    private static void TestTimeout(string workspace)
    {
        var fixture = new Fixture(workspace);
        File.WriteAllText(fixture.Busy, "");
        File.WriteAllText(Path.Combine(fixture.State, "short-timeout"), "");
        fixture.Queue();
        CheckOriginal(fixture, "LR_UPDATE_APPLY_TIMEOUT");
    }

    private static void CheckOriginal(Fixture fixture, string code, bool keepStage = false)
    {
        var status = WaitFor(fixture, "ERROR");
        Require((string)status["code"] == code, "Wrong failure code after rollback. " + status["code"]);
        Require(InstalledVersion(fixture) == OldVersion && File.Exists(Path.Combine(fixture.Plugin, "custom.txt")),
            "The original plugin was not preserved.");
        Require(Directory.Exists(fixture.Stage) == keepStage && !status.ContainsKey("backup"),
            "The failure left the wrong folder layout.");
        WaitForLog(fixture, code);
    }

    private static void TestRejectedStage(string workspace, bool collide)
    {
        var fixture = new Fixture(workspace);
        File.WriteAllText(fixture.Busy, "");
        fixture.Queue();
        var status = WaitFor(fixture, "WAITING");
        if (collide)
        {
            string occupied = Path.Combine(fixture.Root, "PreviewGenerator-" + (string)status["id"] + ".previous");
            Directory.CreateDirectory(occupied);
            File.WriteAllText(Path.Combine(occupied, "existing.txt"), "do not replace");
            File.Delete(fixture.Busy);
            CheckOriginal(fixture, "LR_UPDATE_APPLY_PATH");
            Require(File.Exists(Path.Combine(occupied, "existing.txt")), "A collision overwrote the existing backup.");
        }
        else
        {
            File.AppendAllText(Path.Combine(fixture.Stage, "Uninstall-PreviewGenerator.exe"), "tampered");
            File.Delete(fixture.Busy);
            CheckOriginal(fixture, "LR_UPDATE_APPLY_HASH", true);
        }
    }

    private static void TestUnownedInstallation(string workspace)
    {
        var fixture = new Fixture(workspace);
        ExpectCode("LR_UPDATE_APPLY_PATH", () => QueueFixture(fixture.State,
            Path.Combine(fixture.Stage, "Uninstall-PreviewGenerator.exe"), false));
        File.WriteAllText(Path.Combine(fixture.Plugin, "PreviewGenerator.owner"), "other");
        ExpectCode("LR_UPDATE_APPLY_OWNER", fixture.Queue);
        Require(InstalledVersion(fixture) == OldVersion && Directory.Exists(fixture.Stage), "An unowned installation was changed.");
    }

    private static void TestInterruptedStatus(string workspace)
    {
        var fixture = new Fixture(workspace);
        string id = Guid.NewGuid().ToString("N");
        File.WriteAllText(Path.Combine(fixture.State, "apply-status.json"),
            new JavaScriptSerializer().Serialize(new { id = id, status = "APPLYING", oldVersion = OldVersion, version = NewVersion }));
        var interrupted = ReadFixtureStatus(fixture);
        Require((string)interrupted["status"] == "ERROR" && (string)interrupted["code"] == "LR_UPDATE_APPLY_INTERRUPTED",
            "A stale status still blocks a later update.");
        fixture.Queue();
        var installed = WaitFor(fixture, "INSTALLED");
        Require((string)installed["id"] != id, "The stale id was reused.");
    }

    private static void TestInterruptedSwap(string workspace, bool firstMove, bool visible = false, bool legacy = false,
        int reopenAt = 1)
    {
        var fixture = new Fixture(workspace);
        if (legacy)
            fixture.SelectLegacy();
        string before = legacy ? LegacyVersion : OldVersion;
        string after = legacy ? LegacyUpgradeVersion : NewVersion;
        File.WriteAllText(Path.Combine(fixture.State, firstMove ? "crash-first-move" : "crash-second-move"), "");
        if (visible)
            CrashVisible(fixture);
        else
            fixture.Queue();
        string crash = Path.Combine(fixture.State, "crash-observed");
        var timer = Stopwatch.StartNew();
        while (!File.Exists(crash) && timer.ElapsedMilliseconds < 10000)
            Thread.Sleep(50);
        Require(File.Exists(crash), "The helper did not reach the simulated abrupt exit.");
        RetryAwaitCrash(crash);
        Require(Directory.Exists(fixture.Plugin) != firstMove, "The failed swap fixture has the wrong folder layout.");
        var blocked = PortableApply.ReadApplyStatus(fixture.State, () => true, (p, v) => { }, TestMutex(fixture.State));
        Require((string)blocked["code"] == "LR_UPDATE_APPLY_ROLLBACK" && blocked.ContainsKey("descriptor"),
            "Recovery discarded its descriptor while a process was open.");
        string registered = null;
        string oldVersion;
        string target = PortableApply.RecoveryTarget(fixture.State, out oldVersion);
        Require(target == fixture.Plugin && oldVersion == before, "Dry inspection did not identify interrupted installation.");
        Require(Directory.Exists(fixture.Plugin) != firstMove, "Inspection changed the interrupted target.");
        using (var competing = new System.Threading.Mutex(false, TestMutex(fixture.State)))
            ExpectCode("LR_UPDATE_APPLY_BUSY", () =>
                PortableApply.RecoverOnly(fixture.State, (s,a,b) => {}, () => false, (p,v) => {}, TestMutex(fixture.State)));
        bool waiting = false, recoveryShown = false;
        int checks = 0, waits = 0;
        try
        {
            PortableApply.WaitAndRecover(fixture.State, (phase,a,b) => waiting = phase == "waiting",
                () => waiting, false, () => true, (p,v) => {}, TestMutex(fixture.State));
            throw new Exception("Recovery ignored cancel during waiting.");
        }
        catch (OperationCanceledException) { }
        Require(Directory.Exists(fixture.Plugin) != firstMove, "Cancel changed the interrupted target.");
        waiting = false;
        string repaired = PortableApply.WaitAndRecover(fixture.State, (phase,done,total) => {
            if (phase == "waiting") { waiting = true; waits++; }
            if (phase == "recovery") recoveryShown = true;
        }, () => false, false, () => ++checks == reopenAt, (p, v) => { registered = v; }, TestMutex(fixture.State));
        Require(waiting && checks > reopenAt && (reopenAt == 1 || waits == 2), "Recovery did not wait for Lightroom and resume.");
        Require(recoveryShown && repaired == (firstMove ? "recovered:" + before : "recovered:" + after),
            "Offline recovery did not display progress and confirm the resulting version.");
        var status = PortableApply.ReadApplyStatus(fixture.State, () => false, (p, v) => { registered = v; }, TestMutex(fixture.State));
        if (firstMove)
        {
            Require((string)status["code"] == "LR_UPDATE_APPLY_INTERRUPTED" &&
                (legacy ? File.Exists(Path.Combine(fixture.Legacy, "custom.txt")) && !Directory.Exists(fixture.Plugin) :
                    InstalledVersion(fixture) == OldVersion),
                "The old tree was not restored after an interruption between the two moves.");
            Require(registered == null && !status.ContainsKey("descriptor"), "The restored tree needs no registry update or descriptor.");
        }
        else
        {
            Require((string)status["status"] == "INSTALLED" && InstalledVersion(fixture) == after,
                "Recovery did not finish the transaction after the second move.");
            Require(registered == after && !status.ContainsKey("descriptor"), "The recovered registry update or descriptor was incorrect.");
        }
        if (visible)
        {
            Require(!Directory.Exists(fixture.Stage), "The recovered visible update left its stage behind.");
            CheckVisibleCleanup(fixture);
        }
    }

    private static void RetryAwaitCrash(string flag)
    {
        int id = 0;
        for (int attempt = 0; attempt < 20 && id == 0; attempt++)
        {
            try { int.TryParse(File.ReadAllText(flag), out id); }
            catch (IOException) { }
            if (id == 0)
                Thread.Sleep(20);
        }
        Require(id > 0, "The fixture helper did not publish its process id.");
        try
        {
            using (var process = Process.GetProcessById(id))
                Require(process.WaitForExit(5000) && process.ExitCode == 91, "The fixture helper failed to terminate at the expected point.");
        }
        catch (ArgumentException) { /* The fixture helper already exited. */ }
    }

    private static string TestMutex(string state)
    {
        return @"Local\PreviewGenerator.test." + Path.GetFileName(Path.GetDirectoryName(state));
    }

    private static void WritePlugin(string path, string version)
    {
        Directory.CreateDirectory(path);
        string[] versionParts = version.Split('.');
        File.WriteAllText(Path.Combine(path, "PreviewGenerator.owner"), "com.previewgenerator.lightroom/1");
        File.WriteAllText(Path.Combine(path, "Info.lua"), "local version = { major = " + versionParts[0] + ", minor = " +
            versionParts[1] + ", revision = " + versionParts[2] + ", build = 0 }\n" +
            "return {\n    LrToolkitIdentifier = 'com.previewgenerator.lightroom',\n    VERSION = version,\n}\n");
        File.WriteAllText(Path.Combine(path, "PreviewGeneratorVersion.lua"), "return '" + version + "'\n");
    }

    private static string InstalledVersion(Fixture fixture)
    {
        return File.ReadAllText(Path.Combine(fixture.Plugin, "PreviewGeneratorVersion.lua")).Trim().Split('\'')[1];
    }

    private static Dictionary<string, object> ReadFixtureStatus(Fixture fixture)
    {
        return PortableApply.ReadApplyStatus(fixture.State, () => File.Exists(fixture.Busy),
            (p, v) => File.WriteAllText(Path.Combine(fixture.State, "fake-display-version"), v), TestMutex(fixture.State));
    }

    private static Dictionary<string, object> WaitFor(Fixture fixture, string expected)
    {
        var timer = Stopwatch.StartNew();
        Dictionary<string, object> status = null;
        while (timer.ElapsedMilliseconds < 12000)
        {
            status = ReadFixtureStatus(fixture);
            if (status != null && (string)status["status"] == expected)
                return status;
            if (status != null && (string)status["status"] == "ERROR")
                break;
            Thread.Sleep(50);
        }
        throw new Exception("Expected " + expected + ", got " + new JavaScriptSerializer().Serialize(status));
    }

    private static void WaitForLog(Fixture fixture, string code)
    {
        string path = Path.Combine(fixture.State, "apply.log");
        for (int attempt = 0; attempt < 30; attempt++)
        {
            if (File.Exists(path) && File.ReadAllText(path).Contains(code))
                return;
            Thread.Sleep(50);
        }
        throw new Exception("Missing diagnostic log for " + code);
    }

    private static void ExpectCode(string code, Action operation)
    {
        try { operation(); }
        catch (InvalidOperationException failure)
        {
            Require(failure.Message == code, "Expected " + code + ", got " + failure.Message);
            return;
        }
        throw new Exception("Expected " + code + ", succeeded instead.");
    }

    private static void Require(bool condition, string message)
    {
        if (!condition)
            throw new Exception(message);
    }
}
