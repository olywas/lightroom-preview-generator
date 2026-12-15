using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using Microsoft.Win32;

internal static partial class PortableApply
{
    private const string PluginName = "PreviewGenerator.lrplugin";
    private const string LegacyPluginName = "HayFoto.lrplugin";
    private const string LegacyVersion = "0.1.0";
    private const string LegacyOwner = "pl.hayfoto.lightroom.previews/1";
    private const string LegacyInfoHash = "29696b593e4997802814a41f6e61ba7d62cc114a0e635b9704f6e825bc6640f7";
    private const string OwnerFile = "PreviewGenerator.owner";
    private const string Owner = "com.previewgenerator.lightroom/1";
    private const string Uninstaller = "Uninstall-PreviewGenerator.exe";
    private const string SetupMutex = @"Local\com.previewgenerator.lightroom.setup";
    private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\com.previewgenerator.lightroom";
    private const string StatusFile = "apply-status.json";
    private const string PathError = "LR_UPDATE_APPLY_PATH";
    private const string OwnerError = "LR_UPDATE_APPLY_OWNER";
    private const string VersionError = "LR_UPDATE_APPLY_VERSION";
    private const string HashError = "LR_UPDATE_APPLY_HASH";
    private const string BusyError = "LR_UPDATE_APPLY_BUSY";
    private const string StartError = "LR_UPDATE_APPLY_START";
    private const string ProcessError = "LR_UPDATE_APPLY_PROCESS";
    private const string TimeoutError = "LR_UPDATE_APPLY_TIMEOUT";
    private const string MoveError = "LR_UPDATE_APPLY_SWAP";
    private const string RollbackError = "LR_UPDATE_APPLY_ROLLBACK";
    private const string RegistryError = "LR_UPDATE_APPLY_REGISTRY";
    private const string StorageError = "LR_UPDATE_APPLY_STORAGE";
    private const string InterruptedError = "LR_UPDATE_APPLY_INTERRUPTED";
    private const string RecoveryCloseError = "LR_UPDATE_RECOVERY_CLOSE";
    private const string CancelledCode = "LR_UPDATE_APPLY_CANCELLED";
    private const int WaitLimitMilliseconds = 24 * 60 * 60 * 1000;
    private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    private static readonly Regex IdPattern = new Regex(@"\A[a-f0-9]{32}\z");
    private static readonly Regex HashPattern = new Regex(@"\A[a-f0-9]{64}\z");
    private static readonly Regex VersionPattern = new Regex(@"\A(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\z");
    private static readonly Regex DeviceName = new Regex(@"\A(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[1-9¹²³])\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    internal sealed class Job
    {
        public string id { get; set; }
        public string pluginRoot { get; set; }
        public string stage { get; set; }
        public string oldVersion { get; set; }
        public string version { get; set; }
        public string expectedTreeHash { get; set; }
        public int parentId { get; set; }
        public long parentStart { get; set; }
    }

    private sealed class Swap
    {
        public readonly string Backup;
        public readonly string PreviousTreeHash;
        public readonly string StageDirectoryHash;
        public bool Restoring;

        public Swap(string backup, string previousTreeHash, string stageDirectoryHash)
        {
            Backup = backup;
            PreviousTreeHash = previousTreeHash;
            StageDirectoryHash = stageDirectoryHash;
        }
    }

    private sealed class ApplyFailure : InvalidOperationException
    {
        public ApplyFailure(string code, Exception cause = null) : base(code, cause) { }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfo
    {
        public int size;
        public IntPtr reserved, desktop, title;
        public uint x, y, xSize, ySize, xChars, yChars, fillAttribute, flags;
        public ushort showWindow, reservedSize;
        public IntPtr reservedBytes, input, output, error;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInformation
    {
        public IntPtr process, thread;
        public uint processId, threadId;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateProcessW(string application, StringBuilder command, IntPtr processAttributes,
        IntPtr threadAttributes, [MarshalAs(UnmanagedType.Bool)] bool inheritHandles, uint flags, IntPtr environment,
        string directory, ref StartupInfo startup, out ProcessInformation info);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint WaitForSingleObject(IntPtr handle, uint timeout);

    internal static void Queue(string pluginRoot, string stage, string oldVersion, string newVersion,
        string expectedTreeHash, string stateDirectory)
    {
        QueueCore(new Job
        {
            pluginRoot = pluginRoot, stage = stage, oldVersion = oldVersion,
            version = newVersion, expectedTreeHash = expectedTreeHash
        }, stateDirectory, System.Reflection.Assembly.GetEntryAssembly().Location,
#if PG_TRANSITION
            false); // The external launcher can show its status while installing.
#else
            true);
#endif
    }

    internal static void QueueCore(Job job, string stateDirectory, string executable, bool waitForParent)
    {
        try
        {
            stateDirectory = FullPath(stateDirectory);
            RequirePath(stateDirectory, true);
            using (var queue = OpenLock(stateDirectory, "apply-queue.lock"))
            {
                if (queue == null)
                    throw new ApplyFailure(BusyError);
                using (var worker = OpenLock(stateDirectory, "apply-worker.lock"))
                {
                    if (worker == null)
                        throw new ApplyFailure(BusyError);
                    var state = RepairInterruptedStatus(stateDirectory, ProcessBusy, UpdateRegistry, SetupMutex);
                    if (RecoveryPending(state))
                        throw new ApplyFailure(RollbackError);
                    ClearPreviousRunners(stateDirectory);
                }

                job.id = Guid.NewGuid().ToString("N");
                ValidateJob(job, stateDirectory);
                ValidateOriginal(job);
                ValidatePlugin(job.stage, job.version);
                string source = Path.Combine(job.pluginRoot, @"bin\updates\PreviewGeneratorUpdate.exe");
                string requestedSource = FullPath(executable);
#if PG_TRANSITION
                if (SamePath(requestedSource, FullPath(System.Reflection.Assembly.GetEntryAssembly().Location)))
                    source = requestedSource;
#endif
                if (!SamePath(requestedSource, source))
                    throw new ApplyFailure(PathError);
                RequirePath(source, false);
                if (waitForParent)
                {
                    using (var parent = Process.GetCurrentProcess())
                    {
                        job.parentId = parent.Id;
                        job.parentStart = parent.StartTime.ToUniversalTime().Ticks;
                    }
                }
                StartRunner(stateDirectory, job, source);
            }
        }
        catch (ApplyFailure) { throw; }
        catch (Exception problem) { throw new ApplyFailure(StorageError, problem); }
    }

    internal static int ApplyMain(string[] args)
    {
        return RunScheduled(args, Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "PreviewGeneratorUpdates"), ProcessBusy, UpdateRegistry, SetupMutex, Directory.Move);
    }

    internal static void ApplyVisible(string pluginRoot, string stage, string oldVersion, string newVersion,
        string expectedTreeHash, string stateDirectory, Action<string, long, long> report, Func<bool> cancel)
    {
        ApplyVisibleCore(new Job
        {
            pluginRoot = pluginRoot, stage = stage, oldVersion = oldVersion,
            version = newVersion, expectedTreeHash = expectedTreeHash
        }, stateDirectory, report, cancel, ProcessBusy, UpdateRegistry, SetupMutex, Directory.Move, WaitLimitMilliseconds);
    }

    internal static void ApplyVisibleCore(Job job, string directory, Action<string, long, long> report, Func<bool> cancel,
        Func<bool> processBusy, Action<string, string> updateRegistry, string mutexName, Action<string, string> move,
        int waitLimitMilliseconds)
    {
        job.id = Guid.NewGuid().ToString("N");
        try
        {
            directory = FullPath(directory);
            RequirePath(directory, true);
            using (var queue = OpenLock(directory, "apply-queue.lock"))
            {
                if (queue == null)
                    throw new ApplyFailure(BusyError);
                using (var worker = OpenLock(directory, "apply-worker.lock"))
                {
                    if (worker == null)
                        throw new ApplyFailure(BusyError);
                    var state = RepairInterruptedStatus(directory, processBusy, updateRegistry, mutexName);
                    if (RecoveryPending(state))
                    {
                        var pending = new ApplyFailure(RollbackError);
                        pending.Data["id"] = Value(state, "id") ?? job.id;
                        throw pending;
                    }
                    RunVisible(directory, job, report, cancel, processBusy, updateRegistry, mutexName, move, waitLimitMilliseconds);
                }
            }
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception problem)
        {
            var failure = problem as ApplyFailure ?? new ApplyFailure(StorageError, problem);
            if (!failure.Data.Contains("id"))
            {
                failure.Data["id"] = job.id;
                Log(directory, job, "ERROR", failure.Message, problem);
            }
            throw failure;
        }
    }

    private static void RunVisible(string directory, Job job, Action<string, long, long> report, Func<bool> cancel,
        Func<bool> processBusy, Action<string, string> updateRegistry, string mutexName, Action<string, string> move,
        int waitLimitMilliseconds)
    {
        Swap swap = null;
        string descriptor = JobPath(directory, job.id);
        try
        {
            ValidateJob(job, directory);
            ValidateOriginal(job);
            ValidatePlugin(job.stage, job.version);
            WriteNew(descriptor, Serialize(job));
            SaveStatus(directory, job, "WAITING", "LR_UPDATE_APPLY_WAITING", null, true);
            ReportPhase(report, "waiting");
            WaitAndApply(directory, job, processBusy, updateRegistry, mutexName, move, waitLimitMilliseconds,
                ref swap, report, cancel);
            SaveStatus(directory, job, "INSTALLED", "LR_UPDATE_APPLY_INSTALLED", swap);
            Log(directory, job, "INSTALLED", "LR_UPDATE_APPLY_INSTALLED", null);
        }
        catch (OperationCanceledException problem)
        {
            DiscardIfOriginalIsIntact(directory, job);
            try { SaveStatus(directory, job, "CANCELLED", CancelledCode, null); }
            catch (Exception saveProblem) { Log(directory, job, "ERROR", StorageError, saveProblem); }
            Log(directory, job, "CANCELLED", CancelledCode, null);
            problem.Data["id"] = job.id;
            throw;
        }
        catch (Exception problem)
        {
            if (swap == null)
                DiscardIfOriginalIsIntact(directory, job);
            var failure = problem as ApplyFailure ?? new ApplyFailure(StorageError, problem);
            failure.Data["id"] = job.id;
            if (swap != null)
                failure.Data["preserveStage"] = true;
            RecordFailure(directory, job, failure.Message, swap, failure);
            throw failure;
        }
        finally
        {
            // A successful rollback/installation or cancellation no longer needs its descriptor.
            try
            {
                var state = ReadStatus(directory);
                if (Value(state, "id") != job.id || !state.ContainsKey("descriptor"))
                    RemoveFile(descriptor);
            }
            catch (Exception problem) { Log(directory, job, "ERROR", StorageError, problem); }
        }
    }

    internal static int RunScheduled(string[] args, string directory, Func<bool> processBusy,
        Action<string, string> updateRegistry, string mutexName, Action<string, string> move,
        int waitLimitMilliseconds = WaitLimitMilliseconds)
    {
        Job job = null;
        Swap swap = null;
        try
        {
            if (args.Length != 3 || args[0] != "-ApplyPending" || !IdPattern.IsMatch(args[1]) ||
                !HashPattern.IsMatch(args[2]))
                return 1;
            directory = FullPath(directory);
            RequirePath(directory, true);
            if (!SamePath(System.Reflection.Assembly.GetEntryAssembly().Location, Runner(directory, args[1])))
                return 1;
            using (var worker = OpenLock(directory, "apply-worker.lock"))
            {
                if (worker == null)
                    return 1;
                try
                {
                    var status = ReadStatus(directory);
                    if (Value(status, "status") != "PENDING" || Value(status, "id") != args[1])
                        return 1;
                    string descriptor = ReadText(JobPath(directory, args[1]), 8192);
                    if (TextHash(descriptor) != args[2])
                        throw new ApplyFailure(StartError);
                    job = new JavaScriptSerializer().Deserialize<Job>(descriptor);
                    ValidateJob(job, directory);
                    if (job.id != args[1])
                        throw new ApplyFailure(StartError);
                    SaveStatus(directory, job, "WAITING", "LR_UPDATE_APPLY_WAITING", null);
                    WaitForStart(directory, job);
                    WaitAndApply(directory, job, processBusy, updateRegistry, mutexName, move, waitLimitMilliseconds, ref swap);
                    SaveStatus(directory, job, "INSTALLED", "LR_UPDATE_APPLY_INSTALLED", swap);
                    Log(directory, job, "INSTALLED", "LR_UPDATE_APPLY_INSTALLED", null);
                    return 0;
                }
                catch (Exception problem)
                {
                    string code = ErrorCode(problem);
                    if (job != null && job.id == args[1])
                    {
                        if (swap == null)
                            DiscardIfOriginalIsIntact(directory, job);
                        RecordFailure(directory, job, code, swap, problem);
                    }
                    else
                    {
                        var status = ReadStatus(directory);
                        if (Value(status, "id") == args[1])
                            RecordFailure(directory, new Job { id = args[1], version = Value(status, "version"),
                                oldVersion = Value(status, "oldVersion") }, code, null, problem);
                    }
                    return 1;
                }
                finally
                {
                    RemoveFile(StartPath(directory, args[1]));
                    // Keep the descriptor when recovery may still need to locate either tree.
                    try
                    {
                        var status = ReadStatus(directory);
                        if (Value(status, "id") == args[1] && !status.ContainsKey("descriptor"))
                            RemoveFile(JobPath(directory, args[1]));
                    }
                    catch (Exception) { }
                }
            }
        }
        catch (Exception) { return 1; }
    }

    // A normal update may download while Lightroom is running. Wait here only
    // when an unfinished swap really needs exclusive access to the plug-in.
    internal static string WaitAndRecover(string directory, Action<string,long,long> report,
        Func<bool> cancel, bool silent = false, Func<bool> processBusy = null,
        Action<string,string> registry = null, string mutex = null)
    {
        string previous;
        if (RecoveryTarget(directory, out previous) == null) return "nothing";
        var timer = Stopwatch.StartNew();
        var busy = processBusy ?? ProcessBusy;
        report("waiting", 0, 0);
        while (timer.ElapsedMilliseconds < WaitLimitMilliseconds)
        {
            if (cancel()) throw new OperationCanceledException();
            if (!CheckProcess(busy))
            {
                if (cancel()) throw new OperationCanceledException();
                try { return RecoverOnly(directory, report, busy, registry, mutex); }
                catch (ApplyFailure error)
                {
                    if (error.Message != BusyError && error.Message != RecoveryCloseError) throw;
                    report("waiting", 0, 0);
                }
            }
            if (silent) throw new ApplyFailure(BusyError);
            Thread.Sleep(150);
        }
        throw new ApplyFailure(TimeoutError);
    }

    // Can run from the persistent updater even when the plug-in directory is absent.
    internal static string RecoverOnly(string directory, Action<string,long,long> report,
        Func<bool> processBusy = null, Action<string,string> registry = null, string mutex = null)
    {
        directory = FullPath(directory);
        RequirePath(directory, true);
        if (!RecoveryPending(ReadStatus(directory))) return "nothing";
        report("recovery", 0, 0);
        using (var queue = OpenLock(directory, "apply-queue.lock"))
        using (var worker = queue == null ? null : OpenLock(directory, "apply-worker.lock"))
        {
            if (worker == null) throw new ApplyFailure(BusyError);
            var prior = ReadStatus(directory);
            if (!RecoveryPending(prior)) return "nothing";
            RequireRecoveryIdle(processBusy ?? ProcessBusy);
            var result = RecoverSwap(directory, prior, processBusy ?? ProcessBusy, registry ?? UpdateRegistry, mutex ?? SetupMutex, true);
            if (RecoveryPending(result)) throw new ApplyFailure(RollbackError);
            if (Value(result, "status") == "INSTALLED") return "recovered:" + Value(result, "version");
            if (Value(result, "code") == InterruptedError) return "recovered:" + Value(result, "oldVersion");
            throw new ApplyFailure(RollbackError);
        }
    }

    internal static Dictionary<string, object> ReadApplyStatus(string stateDirectory)
    {
        return ReadApplyStatus(stateDirectory, ProcessBusy, UpdateRegistry, SetupMutex);
    }

    internal static Dictionary<string, object> ReadApplyStatus(string stateDirectory, Func<bool> processBusy,
        Action<string, string> updateRegistry, string mutexName)
    {
        try
        {
            stateDirectory = FullPath(stateDirectory);
            if (!Directory.Exists(stateDirectory))
                return null;
            RequirePath(stateDirectory, true);
            var state = ReadStatus(stateDirectory);
            if (!Active(state) && !RecoveryPending(state))
                return state;
            using (var queue = OpenLock(stateDirectory, "apply-queue.lock"))
            {
                if (queue == null)
                    return ReadStatus(stateDirectory);
                using (var worker = OpenLock(stateDirectory, "apply-worker.lock"))
                    return worker == null ? ReadStatus(stateDirectory) :
                        RepairInterruptedStatus(stateDirectory, processBusy, updateRegistry, mutexName);
            }
        }
        catch (ApplyFailure) { throw; }
        catch (Exception problem) { throw new ApplyFailure(StorageError, problem); }
    }

    private static void StartRunner(string directory, Job job, string source)
    {
        string runner = Runner(directory, job.id);
        try
        {
            File.Copy(source, runner);
            RequirePath(runner, false);
            string descriptor = Serialize(job);
            WriteNew(JobPath(directory, job.id), descriptor);
            SaveStatus(directory, job, "PENDING", "LR_UPDATE_APPLY_STARTING", null);
            var startup = new StartupInfo { size = Marshal.SizeOf(typeof(StartupInfo)) };
            ProcessInformation process;
            var command = new StringBuilder("\"" + runner + "\" -ApplyPending " + job.id + " " + TextHash(descriptor));
            const uint createNoWindow = 0x08000000;
            // Disabling handle inheritance also closes inherited bridge pipe handles outside the three standard streams.
            if (!CreateProcessW(runner, command, IntPtr.Zero, IntPtr.Zero, false, createNoWindow,
                IntPtr.Zero, directory, ref startup, out process))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            CloseHandle(process.thread);
            try
            {
                var timer = Stopwatch.StartNew();
                while (timer.ElapsedMilliseconds < 10000)
                {
                    var status = ReadStatus(directory);
                    if (Value(status, "id") == job.id && Value(status, "status") == "WAITING")
                    {
                        // The worker has no permission to touch the plugin before this acknowledgement.
                        WriteNew(StartPath(directory, job.id), "");
                        return;
                    }
                    if (WaitForSingleObject(process.process, 0) == 0)
                        break;
                    Thread.Sleep(40);
                }
            }
            finally { CloseHandle(process.process); }
            throw new ApplyFailure(StartError);
        }
        catch (Exception problem)
        {
            using (var worker = OpenLock(directory, "apply-worker.lock"))
            {
                if (worker != null)
                {
                    RecordFailure(directory, job, StartError, null, problem);
                    RemoveFile(JobPath(directory, job.id));
                    RemoveFile(runner);
                }
            }
            throw new ApplyFailure(StartError, problem);
        }
    }

    private static void WaitForStart(string directory, Job job)
    {
        var timer = Stopwatch.StartNew();
        while (timer.ElapsedMilliseconds < 15000)
        {
            if (File.Exists(StartPath(directory, job.id)))
            {
                RequirePath(StartPath(directory, job.id), false);
                return;
            }
            Thread.Sleep(40);
        }
        throw new ApplyFailure(StartError);
    }

    private static void WaitAndApply(string directory, Job job, Func<bool> processBusy,
        Action<string, string> updateRegistry, string mutexName, Action<string, string> move, int waitLimitMilliseconds,
        ref Swap swap, Action<string, long, long> report = null, Func<bool> cancel = null)
    {
        var timer = Stopwatch.StartNew();
        if (job.parentId != 0)
            WaitForParent(job, waitLimitMilliseconds);
        while (timer.ElapsedMilliseconds < waitLimitMilliseconds)
        {
            CheckCancellation(cancel);
            if (!CheckProcess(processBusy))
            {
                using (var setup = TrySetupLock(mutexName))
                {
                    if (setup != null && TryApply(directory, job, processBusy, updateRegistry, move, ref swap, report, cancel))
                        return;
                }
            }
            Thread.Sleep(cancel == null ? 750 : 100);
        }
        CheckCancellation(cancel);
        throw new ApplyFailure(TimeoutError);
    }

    private static bool TryApply(string directory, Job job, Func<bool> processBusy,
        Action<string, string> updateRegistry, Action<string, string> move, ref Swap swap,
        Action<string, long, long> report, Func<bool> cancel)
    {
        ValidateJob(job, directory);
        string original = ValidateOriginal(job);
        ValidatePlugin(job.stage, job.version);
        RequirePath(Path.Combine(job.stage, Uninstaller), false);
        if (TreeHash(job.stage) != job.expectedTreeHash)
            throw new ApplyFailure(HashError);
        string stageDirectoryHash = DirectoryHash(job.stage);
        string previous = PreviousPath(job);
        if (Attributes(previous).HasValue)
            throw new ApplyFailure(PathError);
        if (CheckProcess(processBusy))
            return false;
        CheckCancellation(cancel);
        if (report != null)
        {
            ReportPhase(report, "apply");
            CheckCancellation(cancel);
            if (CheckProcess(processBusy))
            {
                ReportPhase(report, "waiting");
                return false;
            }
        }
        ValidateOriginal(job);
        var journal = new Swap(Path.GetFileName(previous), HashTree(original, includeDirectories: true), stageDirectoryHash);
        CheckCancellation(cancel);
        SaveStatus(directory, job, "APPLYING", "LR_UPDATE_APPLY_IN_PROGRESS", journal);
        swap = journal;
        bool originalMoved = false;
        bool stagedMoved = false;
        try
        {
            move(original, previous);
            originalMoved = true;
            ValidatePreviousTree(previous, job, journal.PreviousTreeHash);
            if (Attributes(original).HasValue)
                throw new ApplyFailure(MoveError);
            if (!CheckProcess(processBusy))
            {
                move(job.stage, job.pluginRoot);
                stagedMoved = true;
                ValidateReplacementTree(job.pluginRoot, job, journal);
                try { updateRegistry(job.pluginRoot, job.version); }
                catch (Exception error) { throw new ApplyFailure(RegistryError, error); }
                return true;
            }
            StartRestore(directory, job, journal);
            move(previous, original);
            originalMoved = false;
            swap = null;
            SaveStatus(directory, job, "WAITING", "LR_UPDATE_APPLY_WAITING", null, report != null || cancel != null);
        }
        catch (Exception problem)
        {
            try
            {
                if (originalMoved)
                {
                    StartRestore(directory, job, journal);
                    try { ReportPhase(report, "rollback"); }
                    catch (Exception reportProblem) { Log(directory, job, "ERROR", StorageError, reportProblem); }
                    ValidatePreviousTree(previous, job, journal.PreviousTreeHash);
                    if (stagedMoved)
                    {
                        ValidateReplacementTree(job.pluginRoot, job, journal);
                        move(job.pluginRoot, job.stage);
                        ValidateReplacementTree(job.stage, job, journal);
                    }
                    else if (!Attributes(job.stage).HasValue && Attributes(job.pluginRoot).HasValue)
                        throw new ApplyFailure(RollbackError);
                    move(previous, original);
                    ValidatePreviousTree(original, job, journal.PreviousTreeHash);
                }
                else if (Attributes(previous).HasValue || !Attributes(original).HasValue)
                    throw new ApplyFailure(RollbackError);
                swap = null;
            }
            catch (Exception rollback)
            {
                throw new ApplyFailure(RollbackError, new AggregateException(problem, rollback));
            }
            var failure = problem as ApplyFailure ?? new ApplyFailure(MoveError, problem);
            if (originalMoved)
                failure.Data["restored"] = true;
            throw failure;
        }
        ReportPhase(report, "waiting");
        return false;
    }

    private static void StartRestore(string directory, Job job, Swap swap)
    {
        swap.Restoring = true;
        SaveStatus(directory, job, "APPLYING", "LR_UPDATE_APPLY_IN_PROGRESS", swap);
    }

    private static void ValidateReplacementTree(string path, Job job, Swap swap)
    {
        ValidatePlugin(path, job.version);
        if (TreeHash(path) != job.expectedTreeHash ||
            (swap.StageDirectoryHash != null && DirectoryHash(path) != swap.StageDirectoryHash))
            throw new ApplyFailure(HashError);
    }

    private static void CheckCancellation(Func<bool> cancel)
    {
        if (cancel != null && cancel())
            throw new OperationCanceledException();
    }

    private static void ReportPhase(Action<string, long, long> report, string phase)
    {
        if (report != null)
            report(phase, 0, 0);
    }

    private static void WaitForParent(Job job, int waitLimitMilliseconds)
    {
        if (job.parentId == 0)
            return;
        try
        {
            using (var parent = Process.GetProcessById(job.parentId))
                if (parent.StartTime.ToUniversalTime().Ticks == job.parentStart && !parent.WaitForExit(waitLimitMilliseconds))
                    throw new ApplyFailure(TimeoutError);
        }
        catch (ArgumentException) { /* The originating updater has already exited. */ }
        catch (ApplyFailure) { throw; }
        catch (InvalidOperationException) { /* The originating updater exited before the handle opened. */ }
    }

    private static bool CheckProcess(Func<bool> processBusy)
    {
        try { return processBusy(); }
        catch (Exception problem) { throw new ApplyFailure(ProcessError, problem); }
    }

    internal static bool IsBusyForSetup()
    {
        return CheckProcess(ProcessBusy);
    }

    internal static void ValidateInstalled(string plugin, string version)
    {
        ValidatePlugin(FullPath(plugin), version);
    }

    internal static string SetupPreviousVersion(string target)
    {
        target = FullPath(target);
        if (!SamePath(Path.GetFileName(target), PluginName))
            throw new ApplyFailure(PathError);
        if (RequirePath(target, true, allowMissing: true))
            return ReadPluginVersion(target, allowLegacy: true);
        string legacy = LegacyPath(target);
        if (!RequirePath(legacy, true, allowMissing: true))
            return "";
        ValidateLegacyTree(legacy);
        return LegacyVersion;
    }

    private static bool ProcessBusy()
    {
        return HasProcess("Lightroom") || HasProcess("LightroomClassic") ||
            HasProcess("PreviewGeneratorWorker") || HasProcess("HayFotoWorker");
    }

    private static bool HasProcess(string name)
    {
        var processes = Process.GetProcessesByName(name);
        foreach (var process in processes)
            process.Dispose();
        return processes.Length != 0;
    }

    private static Mutex TrySetupLock(string mutexName)
    {
        bool created;
        var mutex = new Mutex(false, mutexName, out created);
        if (created)
            return mutex;
        mutex.Dispose();
        return null;
    }

    private static void UpdateRegistry(string plugin, string version)
    {
        using (var registry = RegistryKey.OpenBaseKey(RegistryHive.CurrentUser, RegistryView.Registry64))
        using (var check = registry.OpenSubKey(UninstallKey, false))
        {
            if (check == null || !RegistryMatches(check, plugin))
                return;
            using (var write = registry.OpenSubKey(UninstallKey, true))
            {
                if (write == null || !RegistryMatches(write, plugin))
                    throw new ApplyFailure(RegistryError);
                write.SetValue("DisplayVersion", version, RegistryValueKind.String);
            }
        }
    }

    private static bool RegistryMatches(RegistryKey key, string plugin)
    {
        string owner = key.GetValue("PreviewGeneratorOwner", null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
        string location = key.GetValue("InstallLocation", null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
        if (!string.Equals(owner, TextHash(Owner), StringComparison.OrdinalIgnoreCase))
            return false;
        try { return SamePath(FullPath(location), plugin); }
        catch (ApplyFailure) { return false; }
    }

    internal static string TreeHash(string root)
    {
        return HashTree(root, includeDirectories: false);
    }

    private static string DirectoryHash(string root)
    {
        var directories = CollectPaths(root, includeDirectories: true);
        directories.RemoveAll(path => !path.EndsWith("/", StringComparison.Ordinal));
        directories.Sort(StringComparer.Ordinal);
        return TextHash(string.Join("\n", directories));
    }

    private static string HashTree(string root, bool includeDirectories)
    {
        try
        {
            root = FullPath(root);
            var paths = CollectPaths(root, includeDirectories);
            paths.Sort(StringComparer.Ordinal);
            using (var tree = SHA256.Create())
            using (var content = SHA256.Create())
            {
                foreach (string relative in paths)
                {
                    bool directory = relative.EndsWith("/", StringComparison.Ordinal);
                    string path = Path.Combine(root, relative.TrimEnd('/').Replace('/', '\\'));
                    RequirePath(path, directory);
                    string fingerprint = "directory";
                    if (!directory)
                        using (var input = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                            fingerprint = Hex(content.ComputeHash(input));
                    byte[] line = Utf8.GetBytes(fingerprint + "  " + relative + "\n");
                    tree.TransformBlock(line, 0, line.Length, line, 0);
                }
                tree.TransformFinalBlock(new byte[0], 0, 0);
                return Hex(tree.Hash);
            }
        }
        catch (ApplyFailure) { throw; }
        catch (Exception problem) { throw new ApplyFailure(HashError, problem); }
    }

    private static List<string> CollectPaths(string root, bool includeDirectories)
    {
        RequirePath(root, true);
        var collected = new List<string>();
        var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var directories = new Stack<string>();
        directories.Push(root);
        while (directories.Count != 0)
        {
            string directory = directories.Pop();
            RequirePath(directory, true);
            foreach (string path in Directory.EnumerateFileSystemEntries(directory))
            {
                string relative = path.Substring(root.Length + 1).Replace('\\', '/');
                ValidateName(Path.GetFileName(path));
                if (!paths.Add(relative))
                    throw new ApplyFailure(PathError);
                var attributes = File.GetAttributes(path);
                if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.Device)) != 0)
                    throw new ApplyFailure(PathError);
                if ((attributes & FileAttributes.Directory) != 0)
                {
                    directories.Push(path);
                    if (includeDirectories)
                        collected.Add(relative + "/");
                }
                else
                    collected.Add(relative);
            }
        }
        return collected;
    }

    private static void ValidateJob(Job job, string directory)
    {
        if (job == null || job.id == null || !IdPattern.IsMatch(job.id))
            throw new ApplyFailure(StartError);
        var oldVersion = ParseVersion(job.oldVersion);
        var newVersion = ParseVersion(job.version);
        // An explicitly opened setup can repair a build. The online client still requires a newer release.
        if (oldVersion > newVersion)
            throw new ApplyFailure(VersionError);
        if (job.expectedTreeHash == null || !HashPattern.IsMatch(job.expectedTreeHash))
            throw new ApplyFailure(HashError);
        job.pluginRoot = FullPath(job.pluginRoot);
        job.stage = FullPath(job.stage);
        string parent = Path.GetDirectoryName(job.pluginRoot);
        string stageName = Path.GetFileName(job.stage);
        const string prefix = ".pg-stage-";
        if (!SamePath(Path.GetFileName(job.pluginRoot), PluginName) || parent == null ||
            !SamePath(parent, Path.GetDirectoryName(job.stage)) ||
            !stageName.StartsWith(prefix, StringComparison.Ordinal) || !IdPattern.IsMatch(stageName.Substring(prefix.Length)) ||
            IsWithin(directory, job.pluginRoot) || IsWithin(directory, job.stage) ||
            IsWithin(job.pluginRoot, directory) || IsWithin(job.stage, directory) ||
            (job.oldVersion == LegacyVersion &&
                (IsWithin(directory, LegacyPath(job.pluginRoot)) || IsWithin(LegacyPath(job.pluginRoot), directory))))
            throw new ApplyFailure(PathError);
        RequirePath(directory, true);
        RequirePath(parent, true);
    }

    private static string LegacyPath(string target)
    {
        return Path.Combine(Path.GetDirectoryName(target), LegacyPluginName);
    }

    private static string OriginalPath(Job job)
    {
        return job.oldVersion == LegacyVersion ? LegacyPath(job.pluginRoot) : job.pluginRoot;
    }

    private static string ValidateOriginal(Job job)
    {
        if (job.oldVersion == LegacyVersion && RequirePath(job.pluginRoot, true, allowMissing: true))
            throw new ApplyFailure(VersionError);
        string original = OriginalPath(job);
        ValidatePreviousVersion(original, job);
        return original;
    }

    private static void ValidatePreviousVersion(string path, Job job)
    {
        if (job.oldVersion == LegacyVersion)
            ValidateLegacyTree(path);
        else
            ValidatePlugin(path, job.oldVersion, allowLegacy: true);
    }

    private static void ValidatePreviousTree(string path, Job job, string expectedHash)
    {
        ValidatePreviousVersion(path, job);
        if (expectedHash != null)
        {
            if (HashTree(path, includeDirectories: true) != expectedHash)
                throw new ApplyFailure(HashError);
        }
        else
            CollectPaths(path, includeDirectories: false); // Earlier journals did not store a digest.
    }

    private static void ValidateLegacyTree(string path)
    {
        RequirePath(path, true);
        if (ReadText(Path.Combine(path, "HayFoto.owner"), 128, allowMissing: true) != LegacyOwner)
            throw new ApplyFailure(OwnerError);
        string info = ReadText(Path.Combine(path, "Info.lua"), 32768, allowMissing: true);
        if (info == null || NormalizedInfoHash(info) != LegacyInfoHash)
            throw new ApplyFailure(VersionError);
    }

    private static string NormalizedInfoHash(string info)
    {
        return TextHash(info.TrimStart('\uFEFF').Replace("\r\n", "\n").TrimEnd('\n'));
    }

    private static void ValidatePlugin(string path, string version, bool allowLegacy = false)
    {
        if (ReadPluginVersion(path, allowLegacy) != version)
            throw new ApplyFailure(VersionError);
    }

    private static string ReadPluginVersion(string path, bool allowLegacy)
    {
        RequirePath(path, true);
        if (ReadText(Path.Combine(path, OwnerFile), 128, true) != Owner)
            throw new ApplyFailure(OwnerError);
        string info = ReadText(Path.Combine(path, "Info.lua"), 32768);
        if (!Regex.IsMatch(info, @"(?m)^\s*LrToolkitIdentifier\s*=\s*['""]com\.previewgenerator\.lightroom['""]\s*,"))
            throw new ApplyFailure(OwnerError);
        string release = ReadText(Path.Combine(path, "PreviewGeneratorVersion.lua"), 256, true);
        if (release == null && allowLegacy)
        {
            // These releases predate the separate version file. Match their shipped manifests
            // so that a damaged newer installation cannot be classified as an older release.
            string hash = NormalizedInfoHash(info);
            if (hash == "4ec78003e85b883d9d065a99f800304bb660dab62bc48d77fc3cfe9872d38f9d") return "0.1.1";
            if (hash == "8b198f8507eeb0cac422ae732e2d262d3164f55834321e408c819be54de3f2e9") return "0.1.2";
        }
        var match = Regex.Match(release ?? "", @"\A\s*return '([0-9]+\.[0-9]+\.[0-9]+)'\s*\z");
        if (!match.Success)
            throw new ApplyFailure(VersionError);
        string version = match.Groups[1].Value;
        var numbers = ParseVersion(version);
        if (!Regex.IsMatch(info, @"\bmajor\s*=\s*" + numbers.Major + @"\s*,\s*minor\s*=\s*" +
                numbers.Minor + @"\s*,\s*revision\s*=\s*" + numbers.Build + @"\s*[,}]"))
            throw new ApplyFailure(VersionError);
        return version;
    }

    private static Version ParseVersion(string value)
    {
        Version parsed;
        if (value == null || !VersionPattern.IsMatch(value) || !Version.TryParse(value, out parsed))
            throw new ApplyFailure(VersionError);
        return parsed;
    }

    private static string FullPath(string path)
    {
        if (string.IsNullOrEmpty(path) || !Regex.IsMatch(path, @"\A[A-Za-z]:[\\/]"))
            throw new ApplyFailure(PathError);
        foreach (string part in path.Substring(3).TrimEnd('\\', '/').Split('\\', '/'))
            if (part.Length != 0)
                ValidateName(part);
        string full = Path.GetFullPath(path);
        string root = Path.GetPathRoot(full);
        return full.Length == root.Length ? root : full.TrimEnd('\\');
    }

    private static void ValidateName(string component)
    {
        if (component.Length == 0 || component.EndsWith(".", StringComparison.Ordinal) ||
            component.EndsWith(" ", StringComparison.Ordinal) || component.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            DeviceName.IsMatch(component.Split('.')[0].TrimEnd(' ')))
            throw new ApplyFailure(PathError);
    }

    private static bool IsWithin(string child, string parent)
    {
        return SamePath(child, parent) || child.StartsWith(parent.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase);
    }

    private static bool SamePath(string first, string second)
    {
        return string.Equals(first, second, StringComparison.OrdinalIgnoreCase);
    }

    private static FileAttributes? Attributes(string path)
    {
        try { return File.GetAttributes(path); }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    private static bool RequirePath(string path, bool directory, bool allowMissing = false)
    {
        for (string part = path; part != null; part = Path.GetDirectoryName(part))
        {
            var attributes = Attributes(part);
            if (!attributes.HasValue && allowMissing && part == path)
                return false;
            if (!attributes.HasValue || (attributes.Value & (FileAttributes.ReparsePoint | FileAttributes.Device)) != 0 ||
                ((attributes.Value & FileAttributes.Directory) != 0) != directory)
                throw new ApplyFailure(PathError);
            directory = true;
        }
        return true;
    }

    private static FileStream OpenLock(string directory, string name)
    {
        string path = Path.Combine(directory, name);
        RequirePath(directory, true);
        if (Attributes(path).HasValue)
            RequirePath(path, false);
        try { return File.Open(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
        catch (IOException problem)
        {
            if (SharingViolation(problem))
                return null;
            throw;
        }
    }

    private static Dictionary<string, object> ReadStatus(string directory)
    {
        string path = Path.Combine(directory, StatusFile);
        return RetrySharing(() =>
        {
            string text = ReadText(path, 8192, true);
            return text == null ? null : new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(text);
        });
    }

    private static bool SharingViolation(IOException problem)
    {
        int error = problem.HResult & 0xFFFF;
        return error == 32 || error == 33;
    }

    private static T RetrySharing<T>(Func<T> operation)
    {
        for (int attempt = 0; ; attempt++)
        {
            try { return operation(); }
            catch (IOException problem)
            {
                if (attempt == 10 || !SharingViolation(problem))
                    throw;
                Thread.Sleep(20);
            }
        }
    }

    private static bool Active(Dictionary<string, object> status)
    {
        string state = Value(status, "status");
        return state == "PENDING" || state == "WAITING" || state == "APPLYING";
    }

    private static bool RecoveryPending(Dictionary<string, object> status)
    {
        return Value(status, "descriptor") != null &&
            (Value(status, "status") == "APPLYING" || Value(status, "status") == "ERROR");
    }

    private static string Value(Dictionary<string, object> data, string key)
    {
        object value;
        return data != null && data.TryGetValue(key, out value) ? value as string : null;
    }

    private static Dictionary<string, object> RepairInterruptedStatus(string directory, Func<bool> processBusy,
        Action<string, string> updateRegistry, string mutexName)
    {
        var status = ReadStatus(directory);
        if (RecoveryPending(status))
            return RecoverSwap(directory, status, processBusy, updateRegistry, mutexName);
        if (Active(status))
        {
            string id = Value(status, "id");
            string descriptorHash = Value(status, "descriptor");
            var job = new Job { id = id, oldVersion = Value(status, "oldVersion"), version = Value(status, "version") };
            if (descriptorHash != null && id != null && IdPattern.IsMatch(id))
            {
                try
                {
                    string descriptor = ReadText(JobPath(directory, id), 8192);
                    if (TextHash(descriptor) == descriptorHash)
                    {
                        var pending = new JavaScriptSerializer().Deserialize<Job>(descriptor);
                        if (pending.id == id && pending.oldVersion == job.oldVersion && pending.version == job.version)
                            DiscardIfOriginalIsIntact(directory, pending);
                    }
                }
                catch (Exception problem) { Log(directory, job, "ERROR", StorageError, problem); }
            }
            status["status"] = "ERROR";
            status["code"] = InterruptedError;
            status["utc"] = DateTime.UtcNow.ToString("o");
            status.Remove("descriptor");
            PublishStatus(directory, status);
            if (id != null && IdPattern.IsMatch(id))
            {
                RemoveFile(StartPath(directory, id));
                RemoveFile(JobPath(directory, id));
                Log(directory, job, "ERROR", InterruptedError, null);
            }
        }
        return status;
    }

    internal static string RecoveryTarget(string stateDirectory, out string oldVersion)
    {
        oldVersion = null;
        string directory = FullPath(stateDirectory);
        if (!Directory.Exists(directory)) return null;
        RequirePath(directory, true);
        var status = ReadStatus(directory);
        if (!RecoveryPending(status)) return null;
        Job pending = RecoveryJob(directory, status);
        oldVersion = pending.oldVersion;
        return pending.pluginRoot;
    }

    internal static string CompletedBackupDirectory(string stateRoot, string installedPath, string version)
    {
        try
        {
            stateRoot = FullPath(stateRoot);
            if (!RequirePath(stateRoot, true, allowMissing: true))
                return null;
            var status = ReadStatus(stateRoot);
            string id = Value(status, "id");
            if (Value(status, "status") != "INSTALLED" || Value(status, "version") != version ||
                id == null || !IdPattern.IsMatch(id))
                return null;
            string target = FullPath(installedPath);
            string previous = Value(status, "oldVersion");
            if (SamePath(Path.GetFileName(target), LegacyPluginName) && previous == LegacyVersion)
                target = Path.Combine(Path.GetDirectoryName(target), PluginName);
            if (!SamePath(Path.GetFileName(target), PluginName) || Value(status, "targetHash") != TargetHash(target))
                return null;
            var job = new Job { id = id, pluginRoot = target, oldVersion = previous };
            string backup = PreviousPath(job);
            if (Value(status, "backup") != Path.GetFileName(backup))
                return null;
            ValidatePlugin(target, version);
            ValidatePreviousVersion(backup, job);
            return backup;
        }
        catch (Exception) { return null; }
    }

    private static Job RecoveryJob(string directory, Dictionary<string, object> status)
    {
        string id = Value(status, "id");
        if (id == null || !IdPattern.IsMatch(id))
            throw new ApplyFailure(StartError);
        string descriptor = ReadText(JobPath(directory, id), 8192);
        if (TextHash(descriptor) != Value(status, "descriptor"))
            throw new ApplyFailure(StartError);
        var pending = new JavaScriptSerializer().Deserialize<Job>(descriptor);
        ValidateJob(pending, directory);
        string backup = PreviousPath(pending);
        if (pending.id != id || pending.oldVersion != Value(status, "oldVersion") || pending.version != Value(status, "version") ||
            Path.GetFileName(backup) != Value(status, "backup"))
            throw new ApplyFailure(StartError);
        return pending;
    }

    private static Dictionary<string, object> RecoverSwap(string directory, Dictionary<string, object> status,
        Func<bool> processBusy, Action<string, string> updateRegistry, string mutexName, bool signalBusy = false)
    {
        string id = Value(status, "id");
        var job = new Job { id = id, oldVersion = Value(status, "oldVersion"), version = Value(status, "version") };
        try
        {
            Job pending = RecoveryJob(directory, status);
            string backup = PreviousPath(pending);
            string original = OriginalPath(pending);
            string hash = Value(status, "previousTreeHash");
            string stageDirectoryHash = Value(status, "stageDirectoryHash");
            if ((status.ContainsKey("previousTreeHash") || pending.oldVersion == LegacyVersion) &&
                (hash == null || !HashPattern.IsMatch(hash)))
                throw new ApplyFailure(StartError);
            if (status.ContainsKey("stageDirectoryHash") &&
                (stageDirectoryHash == null || !HashPattern.IsMatch(stageDirectoryHash)))
                throw new ApplyFailure(StartError);
            var swap = new Swap(Path.GetFileName(backup), hash, stageDirectoryHash) { Restoring = Value(status, "restoring") == "true" };
            using (var setup = TrySetupLock(mutexName))
            {
                if (setup == null) throw new ApplyFailure(BusyError);
                RequireRecoveryIdle(processBusy);
                RecoverTrees(directory, pending, swap, backup, original, processBusy, updateRegistry);
                RemoveFile(StartPath(directory, id));
                RemoveFile(JobPath(directory, id));
                return ReadStatus(directory);
            }
        }
        catch (Exception cause)
        {
            if (signalBusy && cause is ApplyFailure && (cause.Message == BusyError || cause.Message == RecoveryCloseError))
                throw;
            return DeferRecovery(directory, status, job, cause);
        }
    }

    private static void RequireRecoveryIdle(Func<bool> processBusy)
    {
        if (CheckProcess(processBusy))
            throw new ApplyFailure(RecoveryCloseError);
    }

    private static void RecoverTrees(string directory, Job job, Swap swap, string backup, string original,
        Func<bool> processBusy, Action<string, string> updateRegistry)
    {
        bool hasBackup = Attributes(backup).HasValue;
        bool hasTarget = Attributes(job.pluginRoot).HasValue;
        if (job.oldVersion == LegacyVersion && Attributes(original).HasValue && (hasBackup || hasTarget))
            throw new ApplyFailure(RollbackError);
        if (hasBackup)
            ValidatePreviousTree(backup, job, swap.PreviousTreeHash);
        if (hasBackup && hasTarget)
        {
            if (Attributes(job.stage).HasValue)
                throw new ApplyFailure(RollbackError);
            ValidateReplacementTree(job.pluginRoot, job, swap);
            RequireRecoveryIdle(processBusy);
            if (!swap.Restoring)
            {
                updateRegistry(job.pluginRoot, job.version);
                SaveStatus(directory, job, "INSTALLED", "LR_UPDATE_APPLY_INSTALLED", swap);
                Log(directory, job, "INSTALLED", "LR_UPDATE_APPLY_INSTALLED", null);
                return;
            }
            Directory.Move(job.pluginRoot, job.stage);
        }
        if (hasBackup)
        {
            RequireRecoveryIdle(processBusy);
            Directory.Move(backup, original);
        }
        ValidatePreviousTree(original, job, swap.PreviousTreeHash);
        DiscardIfOriginalIsIntact(directory, job, swap.StageDirectoryHash);
        SaveStatus(directory, job, "ERROR", InterruptedError, null);
        Log(directory, job, "ERROR", InterruptedError, null);
    }

    private static Dictionary<string, object> DeferRecovery(string directory, Dictionary<string, object> status,
        Job job, Exception cause)
    {
        if (Value(status, "status") == "ERROR" && Value(status, "code") == RollbackError)
            return status;
        status["status"] = "ERROR";
        status["code"] = RollbackError;
        status["utc"] = DateTime.UtcNow.ToString("o");
        PublishStatus(directory, status);
        Log(directory, job, "ERROR", RollbackError, cause);
        return status;
    }

    private static void DiscardIfOriginalIsIntact(string directory, Job job, string stageDirectoryHash = null)
    {
        try
        {
            ValidateJob(job, directory);
            ValidateOriginal(job);
            if (stageDirectoryHash != null && Directory.Exists(job.stage) && DirectoryHash(job.stage) != stageDirectoryHash)
                return;
            DiscardStage(job.stage, job.expectedTreeHash);
        }
        catch (Exception problem) { Log(directory, job, "ERROR", StorageError, problem); }
    }

    private static string ReadText(string path, int limit, bool allowMissing = false)
    {
        if (!RequirePath(path, false, allowMissing))
            return null;
        try
        {
            using (var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
            {
                if (file.Length > limit)
                    throw new ApplyFailure(StorageError);
                using (var reader = new BinaryReader(file))
                    return Utf8.GetString(reader.ReadBytes((int)file.Length));
            }
        }
        catch (FileNotFoundException)
        {
            if (allowMissing)
                return null;
            throw;
        }
    }

    private static string Serialize(object data)
    {
        return new JavaScriptSerializer().Serialize(data);
    }

    private static void WriteNew(string path, string text)
    {
        RequirePath(Path.GetDirectoryName(path), true);
        byte[] bytes = Utf8.GetBytes(text);
        using (var file = File.Open(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            file.Write(bytes, 0, bytes.Length);
            file.Flush(true);
        }
    }

    private static void SaveStatus(string directory, Job job, string status, string code, Swap swap,
        bool protectDescriptor = false)
    {
        var data = new Dictionary<string, object>
        {
            { "status", status }, { "code", code }, { "id", job.id }, { "oldVersion", job.oldVersion },
            { "version", job.version }, { "utc", DateTime.UtcNow.ToString("o") }
        };
        if (swap != null)
        {
            data["backup"] = swap.Backup;
            if (swap.PreviousTreeHash != null)
                data["previousTreeHash"] = swap.PreviousTreeHash;
            if (swap.StageDirectoryHash != null)
                data["stageDirectoryHash"] = swap.StageDirectoryHash;
            if (swap.Restoring)
                data["restoring"] = "true";
            if (status == "INSTALLED")
                data["targetHash"] = TargetHash(job.pluginRoot);
        }
        if (protectDescriptor || swap != null && status != "INSTALLED")
            data["descriptor"] = TextHash(Serialize(job));
        PublishStatus(directory, data);
    }

    private static void PublishStatus(string directory, Dictionary<string, object> data)
    {
        string path = Path.Combine(directory, StatusFile);
        string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            WriteNew(temp, Serialize(data));
            RetrySharing(() =>
            {
                if (Attributes(path).HasValue)
                {
                    RequirePath(path, false);
                    File.Replace(temp, path, null);
                }
                else
                    File.Move(temp, path);
                return true;
            });
        }
        finally { RemoveFile(temp); }
    }

    private static void RecordFailure(string directory, Job job, string code, Swap swap, Exception problem)
    {
        Log(directory, job, "ERROR", code, problem);
        try { SaveStatus(directory, job, "ERROR", code, swap); }
        catch (Exception reportProblem) { Log(directory, job, "ERROR", StorageError, reportProblem); }
    }

    private static void Log(string directory, Job job, string status, string code, Exception problem)
    {
        try
        {
            string path = Path.Combine(directory, "apply.log");
            RequirePath(directory, true);
            if (Attributes(path).HasValue)
            {
                RequirePath(path, false);
                if (new FileInfo(path).Length >= 128 * 1024)
                {
                    string previous = path + ".previous";
                    RemoveFile(previous);
                    File.Move(path, previous);
                }
            }
            string line = Serialize(new
            {
                utc = DateTime.UtcNow.ToString("o"), component = "PreviewGeneratorUpdate", phase = "apply",
                id = job.id, status = status, code = code, oldVersion = job.oldVersion, version = job.version,
                failure = FailureDetail(problem)
            });
            File.AppendAllText(path, line + "\n", Utf8);
        }
        catch (Exception) { /* A logging failure must never interrupt an installation or rollback. */ }
    }

    private static string FailureDetail(Exception problem)
    {
        if (problem == null)
            return null;
        string detail = problem.GetType().Name + "/" + problem.HResult.ToString("X8");
        var aggregate = problem as AggregateException;
        if (aggregate != null)
        {
            foreach (Exception cause in aggregate.InnerExceptions)
                detail += " " + FailureDetail(cause);
        }
        else if (problem.InnerException != null)
            detail += " " + FailureDetail(problem.InnerException);
        return detail;
    }

    private static string ErrorCode(Exception problem)
    {
        return problem is ApplyFailure ? problem.Message : StorageError;
    }

    private static string Hex(byte[] bytes)
    {
        return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
    }

    private static string TextHash(string value)
    {
        using (var hash = SHA256.Create())
            return Hex(hash.ComputeHash(Utf8.GetBytes(value)));
    }

    private static string PreviousPath(Job job)
    {
        return Path.Combine(Path.GetDirectoryName(job.pluginRoot), "PreviewGenerator-" + job.id + ".previous");
    }

    private static string TargetHash(string path)
    {
        return TextHash(path.ToUpperInvariant());
    }

    private static string Runner(string directory, string id)
    {
        return Path.Combine(directory, "apply-runner-" + id + ".exe");
    }

    private static string JobPath(string directory, string id)
    {
        return Path.Combine(directory, "apply-job-" + id + ".json");
    }

    private static string StartPath(string directory, string id)
    {
        return Path.Combine(directory, "apply-start-" + id);
    }

    private static void RemoveFile(string path)
    {
        try
        {
            if (Attributes(path).HasValue)
            {
                RequirePath(path, false);
                File.Delete(path);
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        catch (ApplyFailure) { }
    }

    // Never clean a renamed, edited or unrecognized directory after a failed hand-off.
    internal static void DiscardStage(string stage, string hash)
    {
        try
        {
            if (stage == null || hash == null || !HashPattern.IsMatch(hash)) return;
            var full = FullPath(stage);
            if (!Regex.IsMatch(Path.GetFileName(full), @"\A\.pg-stage-[a-f0-9]{32}\z") ||
                !Directory.Exists(full) || TreeHash(full) != hash) return;
            Directory.Delete(full, true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        catch (ApplyFailure) { }
    }

    private static void ClearPreviousRunners(string directory)
    {
        foreach (string path in Directory.EnumerateFiles(directory, "apply-runner-*.exe"))
            if (Regex.IsMatch(Path.GetFileName(path), @"\Aapply-runner-[a-f0-9]{32}\.exe\z"))
                RemoveFile(path);
    }
}
