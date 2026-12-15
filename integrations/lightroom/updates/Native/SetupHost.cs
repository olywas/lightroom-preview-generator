using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

internal static class SetupHost
{
    private const string PluginName = "PreviewGenerator.lrplugin";
    private const string LegacyPluginName = "HayFoto.lrplugin";
    private const string LegacyVersion = "0.1.0";
    private const string RegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\com.previewgenerator.lightroom";
    private const string DefaultParent = @"Adobe\Lightroom\Modules";
    private const string StateName = "PreviewGeneratorUpdates";
    private const string ResourcesError = "LR_UPDATE_SETUP_RESOURCES";
    private const string PathError = "LR_UPDATE_SETUP_PATH";
    private const string LegacyConflictError = "LR_UPDATE_SETUP_LEGACY_CONFLICT";
    private const string LegacyMissingError = "LR_UPDATE_SETUP_LEGACY_MISSING";
    private const string ChangedError = "LR_UPDATE_SETUP_CHANGED";
    private const string DowngradeError = "LR_UPDATE_SETUP_DOWNGRADE";
    private const string HashError = "LR_UPDATE_SETUP_HASH";
    private const string ArchiveError = "LR_UPDATE_SETUP_ARCHIVE";
    private const string StorageError = "LR_UPDATE_SETUP_STORAGE";
    private const string EngineError = "LR_UPDATE_SETUP_ENGINE";
    private const string ValidationError = "LR_UPDATE_SETUP_VALIDATION";
    private const string PresetError = "LR_UPDATE_SETUP_PRESET";
    private const string PresetRetainedError = "LR_UPDATE_SETUP_PRESET_RETAINED";
    private const string BusyError = "LR_UPDATE_APPLY_BUSY";
    private const string TimeoutError = "LR_UPDATE_APPLY_TIMEOUT";
    private const string RecoveryClose = "LR_UPDATE_RECOVERY_CLOSE";
    private const int WaitLimit = 24 * 60 * 60 * 1000;
    private const int ResourceLimit = 160 * 1024 * 1024;
    private const int FileLimit = 128;
    private const string IsolatedOption = "/S /ISOLATED";
    private const string IsolatedPrefix = IsolatedOption + " /D=";
    private const string IsolatedCompletePrefix = IsolatedOption + " /COMPLETE /D=";
    private const string IsolatedFreshPrefix = IsolatedOption + " /FRESH /D=";
    private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    private static readonly Regex HashPattern = new Regex(@"\A[a-f0-9]{64}\z");
    private static readonly Assembly Entry = Assembly.GetExecutingAssembly();

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern bool CreateDirectoryW(string path, IntPtr security);

    [STAThread]
    public static int Main(string[] args)
    {
        string command = Environment.CommandLine;
        int executableEnd = command.StartsWith("\"", StringComparison.Ordinal) ? command.IndexOf('"', 1) + 1 :
            command.IndexOfAny(new[] { ' ', '\t' });
        string arguments = executableEnd >= 0 ? command.Substring(executableEnd).TrimStart() : "";
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        string language = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "pl" ? "pl" : "en";
        string version = null;
        bool silent = args.Length > 0;
        bool isolated = arguments.StartsWith(IsolatedOption, StringComparison.Ordinal);
        try
        {
            if (isolated)
                return RunIsolated(arguments, appData, local);
            if (silent && (args.Length != 1 || args[0] != "/S"))
                return 2;
            if (string.IsNullOrEmpty(local) || string.IsNullOrEmpty(appData))
                throw Failure(PathError);

            version = TextResource("version.txt", false, 32);
            ReadVersion(version, ResourcesError);
            string state = Path.Combine(local, StateName);
            string fallback = Path.Combine(appData, DefaultParent, PluginName);
            string previousVersion;
            string recovery = PortableApply.RecoveryTarget(state, out previousVersion);
            string initial = SelectTarget(recovery, ReadRegisteredTarget(),
                PreferredTarget(), fallback);
            string inspectedVersion = null;
            Func<string, string> inspect = path =>
            {
                inspectedVersion = InspectSelected(path, version, state);
                return inspectedVersion;
            };
            Func<string, Action<string, long, long>, Func<bool>, string> operation = (path, report, cancel) =>
                PreviewGeneratorUpdate.VisibleOperation(local, version, report, cancel, (notify, stop) =>
                {
                    string installed = Install(path, version, state, inspectedVersion, notify, stop, silent, PortableApply.ApplyVisible);
                    // A legacy copy in Modules may predate the preset and Windows registration.
                    // Keep manually added installations in other locations portable.
                    string canonical = CanonicalDestination(Destination(path, allowLegacy: true));
                    if (!String.IsNullOrEmpty(inspectedVersion) && SamePath(canonical, fallback))
                        CompleteMigration(state, canonical, notify);
                    return new Dictionary<string, object> { { "code", "LR_UPDATE_INSTALLED" }, { "version", installed } };
                });
            if (silent)
            {
                operation(initial, (phase, done, total) => {}, () => false);
                return 0;
            }
            return UpdateWindow.RunSetup(language, local, version, initial, inspect, operation);
        }
        catch (Exception problem)
        {
            if (isolated) return 1;
            string code = Regex.IsMatch(problem.Message, @"\ALR_UPDATE_[A-Z0-9_]{1,70}\z") ?
                problem.Message : EngineError;
            string id = problem.Data["id"] as string;
            if (id == null && !string.IsNullOrEmpty(local))
            {
                id = Guid.NewGuid().ToString("N");
                PreviewGeneratorUpdate.Record(local, version, "setup", code, id, problem);
            }
            if (!silent)
                MessageBox.Show(PreviewGeneratorUpdate.Message(code, language) + "\n\n" + code + " / " + id,
                    "Preview Generator", MessageBoxButtons.OK, MessageBoxIcon.Error);
            if (code == BusyError || code == RecoveryClose) return 11;
            if (code == PresetError) return 13;
            if (code == PresetRetainedError) return 14;
            if (code == PathError || code == DowngradeError || code == ChangedError ||
                code == LegacyConflictError || code == LegacyMissingError ||
                code == "LR_UPDATE_APPLY_OWNER") return 2;
            return 1;
        }
    }

    internal static string SelectTarget(string recovery, string registered, string preferred, string fallback)
    {
        if (recovery != null) return recovery;
        string valid = OwnedTarget(registered);
        return valid ?? OwnedTarget(preferred) ?? fallback;
    }

    private static string PreferredTarget()
    {
        try { return TextResource("preferred.txt", true, 2048); }
        catch (InvalidOperationException) { return null; }
    }

    private static string ReadRegisteredTarget()
    {
        foreach (var view in new[] { RegistryView.Registry64, RegistryView.Registry32 })
        {
            using (var registry = RegistryKey.OpenBaseKey(RegistryHive.CurrentUser, view))
            using (var key = registry.OpenSubKey(RegistryPath, false))
            {
                if (key == null) continue;
                string owner = key.GetValue("PreviewGeneratorOwner", null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
                string location = key.GetValue("InstallLocation", null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
                if (PortableApply.IsSetupOwnerHash(owner))
                {
                    string known = OwnedTarget(location);
                    if (known != null) return known;
                }
            }
        }
        return null;
    }

    private static string OwnedTarget(string candidate)
    {
        if (string.IsNullOrEmpty(candidate)) return null;
        try
        {
            string path = Destination(candidate);
            return PortableApply.SetupVersion(path) == "" ? null : path;
        }
        catch (InvalidOperationException) { return null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    internal static string Inspect(string target, string version)
    {
        string selected = Destination(target, allowLegacy: true);
        string path = CanonicalDestination(selected);
        bool legacy = IsLegacyDestination(selected);
        if (legacy)
        {
            if (!Exists(selected)) throw Failure(LegacyMissingError);
            if (Exists(path)) throw Failure(LegacyConflictError);
        }
        string installed = PortableApply.SetupPreviousVersion(path);
        if (legacy && installed != LegacyVersion)
            throw Failure(installed == "" ? LegacyMissingError : LegacyConflictError);
        if (installed == "" && Path.GetDirectoryName(path).Length > 155) throw Failure(PathError);
        if (installed != "" && ReadVersion(installed, ResourcesError) > ReadVersion(version, ResourcesError))
            throw Failure(DowngradeError);
        return installed;
    }

    private static string InspectSelected(string target, string version, string state)
    {
        string selected = Destination(target, allowLegacy: true);
        string oldVersion;
        string recovery = PortableApply.RecoveryTarget(state, out oldVersion);
        if (recovery == null) return Inspect(selected, version);
        if (!SamePath(CanonicalDestination(selected), recovery)) throw Failure("LR_UPDATE_APPLY_ROLLBACK");
        // The old name can already be in the backup. Recovery validates both trees under the lock.
        if (IsLegacyDestination(selected) && oldVersion != LegacyVersion)
            throw Failure("LR_UPDATE_APPLY_ROLLBACK");
        return oldVersion;
    }

    private static string Install(string target, string version, string state, string confirmedVersion,
        Action<string, long, long> report, Func<bool> cancel, bool silent,
        Action<string, string, string, string, string, string, Action<string, long, long>, Func<bool>> apply)
    {
        string previous = InspectSelected(target, version, state);
        if (confirmedVersion != null && previous != confirmedVersion)
            throw Failure(ChangedError);
        target = CanonicalDestination(Destination(target, allowLegacy: true));
        string recoveryVersion;
        string recovery = PortableApply.RecoveryTarget(state, out recoveryVersion);
        if (recovery != null)
        {
            if (!SamePath(target, recovery)) throw Failure("LR_UPDATE_APPLY_ROLLBACK");
            string recovered = PortableApply.WaitAndRecover(state, report, cancel, silent);
            previous = Inspect(target, version);
            if (recovered == "recovered:" + version && previous == version &&
                PortableApply.TreeHash(target) == HashResource("tree.sha256"))
            {
                report("validated", 0, 0);
                return version;
            }
            if (previous != recoveryVersion) throw Failure(ChangedError);
        }
        CheckCancel(cancel);
        EnsureDirectory(state);
        if (previous == "")
        {
            // NSIS also checks that the target is still absent under its setup lock.
            report("verify", 0, 0);
            RunEngine(state, "/S /FRESH /D=" + target, (start) =>
                WaitAndInstall(PortableApply.IsBusyForSetup, () => {
                    if (Inspect(target, version) != "") throw Failure(ChangedError);
                    return start();
                }, () => VerifyFresh(target, version), report, cancel, WaitLimit, silent), cancel);
        }
        else
        {
            if (silent && PortableApply.IsBusyForSetup()) throw Failure(BusyError);
            InstallPayload(target, state, previous, version, report, cancel, apply);
        }
        return version;
    }

    private static void CompleteMigration(string state, string target, Action<string, long, long> report)
    {
        try
        {
            string expected = HashResource("tree.sha256");
            RunEngine(state, "/S /COMPLETE /D=" + target, start => {
                if (PortableApply.TreeHash(target) != expected) throw Failure(ValidationError);
                int exit = start();
                if (exit == 13) throw Failure(PresetRetainedError);
                if (exit == 15) report("presetConflict", 0, 0);
                else if (exit != 0) throw EngineFailure(exit);
            }, () => false);
        }
        catch (Exception problem)
        {
            if (problem.Message == PresetRetainedError) throw;
            // The verified swap is already committed and its backup remains available.
            throw Failure("LR_UPDATE_SETUP_FINISH", problem);
        }
    }

    private static void VerifyFresh(string target, string version)
    {
        try
        {
            PortableApply.ValidateInstalled(target, version);
            // NSIS verifies the embedded file digests before its atomic rename. Its
            // generated uninstaller can differ from the separately built ZIP copy.
            foreach (string file in PortableBundle.RequiredPayloadFileNames())
                PortableApply.CheckSetupFile(Path.Combine(target, file.Replace('/', '\\')));
        }
        catch (Exception problem) { throw Failure(ValidationError, problem); }
    }

    private static void InstallPayload(string target, string state, string previous, string version,
        Action<string, long, long> report, Func<bool> cancel,
        Action<string, string, string, string, string, string, Action<string, long, long>, Func<bool>> apply)
    {
        string stage = Path.Combine(Path.GetDirectoryName(target), ".pg-stage-" + Guid.NewGuid().ToString("N"));
        string expected = HashResource("tree.sha256");
        bool staged = false;
        bool preserve = false;
        try
        {
            using (var payload = RequiredResource("payload.zip"))
                ExtractPayload(payload, HashResource("payload.sha256"), expected, stage, report, cancel);
            staged = true;
            apply(target, stage, previous, version, expected, state, report, cancel);
            report("validated", 0, 0);
        }
        catch (Exception problem)
        {
            preserve = Equals(problem.Data["preserveStage"], true);
            throw;
        }
        finally
        {
            if (staged && !preserve) PortableApply.DiscardStage(stage, expected);
        }
    }

    internal static void ExtractPayload(Stream source, string zipHash, string treeHash, string stage,
        Action<string, long, long> report, Func<bool> cancel)
    {
        bool created = false;
        bool complete = false;
        var createdFiles = new List<string>();
        try
        {
            CheckResourceSize(source);
            report("verify", 0, 0);
            if (Digest(source, cancel) != zipHash) throw Failure(HashError);
            source.Position = 0;
            using (var archive = new ZipArchive(source, ZipArchiveMode.Read, true, Utf8))
            {
                long total = ValidateEntries(archive);
                report("extract", 0, total);
                CheckCancel(cancel);
                PortableApply.CheckSetupDirectory(Path.GetDirectoryName(stage), false);
                CreateDirectoryExclusive(stage);
                created = true;
                long done = 0;
                var buffer = new byte[64 * 1024];
                foreach (var entry in archive.Entries)
                {
                    string file = Path.Combine(stage, entry.FullName.Replace('/', '\\'));
                    EnsureDirectory(Path.GetDirectoryName(file));
                    using (var input = entry.Open())
                    using (var output = File.Open(file, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    {
                        createdFiles.Add(file);
                        long remaining = entry.Length;
                        int count;
                        while ((count = input.Read(buffer, 0, buffer.Length)) != 0)
                        {
                            CheckCancel(cancel);
                            remaining -= count;
                            if (remaining < 0) throw Failure(ArchiveError);
                            output.Write(buffer, 0, count);
                            done += count;
                            report("extract", done, total);
                        }
                        if (remaining != 0) throw Failure(ArchiveError);
                        output.Flush(true);
                    }
                }
            }
            CheckCancel(cancel);
            if (PortableApply.TreeHash(stage) != treeHash) throw Failure(HashError);
            complete = true;
        }
        catch (InvalidDataException problem) { throw Failure(ArchiveError, problem); }
        catch (DecoderFallbackException problem) { throw Failure(ArchiveError, problem); }
        catch (IOException problem) { throw Failure(StorageError, problem); }
        catch (UnauthorizedAccessException problem) { throw Failure(StorageError, problem); }
        finally
        {
            if (created && !complete) RemoveCreatedFiles(stage, createdFiles);
        }
    }

    private static long ValidateEntries(ZipArchive archive)
    {
        var required = new HashSet<string>(PortableBundle.RequiredPayloadFileNames(), StringComparer.Ordinal);
        var entries = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (archive.Entries.Count < required.Count || archive.Entries.Count > FileLimit)
            throw Failure(ArchiveError);
        long total = 0;
        foreach (var entry in archive.Entries)
        {
            int unixType = (entry.ExternalAttributes >> 16) & 0xF000;
            string path = entry.FullName;
            if (!PortableBundle.IsPayloadFile(path) || !entries.Add(path) ||
                (entry.ExternalAttributes & (int)(FileAttributes.Directory | FileAttributes.ReparsePoint | FileAttributes.Device)) != 0 ||
                (unixType != 0 && unixType != 0x8000) || entry.Length <= 0 || entry.Length > ResourceLimit - total)
                throw Failure(ArchiveError);
            required.Remove(path);
            total += entry.Length;
        }
        if (required.Count != 0) throw Failure(ArchiveError);
        return total;
    }

    internal static void WaitAndInstall(Func<bool> busy, Func<int> start, Action validate,
        Action<string, long, long> report, Func<bool> cancel, int waitLimit, bool silent = false)
    {
        report("waiting", 0, 0);
        var timer = Stopwatch.StartNew();
        while (timer.ElapsedMilliseconds < waitLimit)
        {
            CheckCancel(cancel);
            if (!busy())
            {
                report("setup", 0, 0);
                CheckCancel(cancel);
                int exit = start();
                if (exit == 14)
                {
                    validate();
                    throw EngineFailure(exit);
                }
                if (exit == 0 || exit == 15)
                {
                    validate();
                    report("validated", 0, 0);
                    if (exit == 15) report("presetConflict", 0, 0);
                    return;
                }
                if (exit != 4 && exit != 6 && exit != 11)
                    throw EngineFailure(exit);
                report("waiting", 0, 0);
            }
            if (silent) throw Failure(BusyError);
            Thread.Sleep(150);
        }
        throw Failure(TimeoutError);
    }

    private static InvalidOperationException EngineFailure(int exit)
    {
        string code;
        switch (exit)
        {
            case 2: code = PathError; break;
            case 5: code = "LR_UPDATE_APPLY_ROLLBACK"; break;
            case 7: code = "LR_UPDATE_APPLY_PROCESS"; break;
            case 9: code = "LR_UPDATE_APPLY_REGISTRY"; break;
            case 13: code = PresetError; break;
            case 14: code = PresetRetainedError; break;
            default: code = EngineError; break;
        }
        return Failure(code, new ExternalException("Setup engine exit code.", exit));
    }

    internal static string IsolatedTarget(string args, string sandbox, string working, string realAppData)
    {
        string prefix = args.StartsWith(IsolatedCompletePrefix, StringComparison.Ordinal) ? IsolatedCompletePrefix :
            args.StartsWith(IsolatedFreshPrefix, StringComparison.Ordinal) ? IsolatedFreshPrefix : IsolatedPrefix;
        if (!args.StartsWith(prefix, StringComparison.Ordinal) || string.IsNullOrEmpty(sandbox)) return null;
        try
        {
            if (!SamePath(sandbox, PortableApply.SetupFullPath(sandbox)) || !SamePath(working, sandbox) ||
                Path.GetDirectoryName(sandbox) == null || Within(sandbox, realAppData)) return null;
            PortableApply.CheckSetupDirectory(sandbox, false);
            string target = Destination(args.Substring(prefix.Length));
            if (!Within(target, sandbox) || Within(target, Path.Combine(sandbox, DefaultParent))) return null;
            return target;
        }
        catch (InvalidOperationException) { return null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    private static int RunIsolated(string args, string realAppData, string realLocal)
    {
        string sandbox = Environment.GetEnvironmentVariable("APPDATA");
        if (string.IsNullOrEmpty(sandbox) || Within(sandbox, realLocal) ||
            !SamePath(sandbox, Environment.GetEnvironmentVariable("LOCALAPPDATA")) ||
            !SamePath(sandbox, Environment.GetEnvironmentVariable("TMP")) ||
            !SamePath(sandbox, Environment.GetEnvironmentVariable("TEMP")))
            return 10;
        string target = IsolatedTarget(args, sandbox, Environment.CurrentDirectory, realAppData);
        if (target == null) return 10;
        string prefix = args.StartsWith(IsolatedCompletePrefix, StringComparison.Ordinal) ? IsolatedCompletePrefix :
            args.StartsWith(IsolatedFreshPrefix, StringComparison.Ordinal) ? IsolatedFreshPrefix : IsolatedPrefix;
        int exit = 1;
        // The isolated engine validates ownership and exposes its original exit codes to the test suite.
        RunEngine(sandbox, prefix + target, start => exit = start(), () => false);
        return exit;
    }

    private static void RunEngine(string parent, string args, Action<Func<int>> run, Func<bool> cancel)
    {
        string directory = Path.Combine(parent, ".pg-engine-" + Guid.NewGuid().ToString("N"));
        string executable = Path.Combine(directory, "engine.exe");
        string expected = HashResource("engine.sha256");
        bool created = false;
        var createdFiles = new List<string>();
        try
        {
            CheckCancel(cancel);
            PortableApply.CheckSetupDirectory(parent, false);
            CreateDirectoryExclusive(directory);
            created = true;
            using (var source = RequiredResource("engine.exe"))
            {
                CheckResourceSize(source);
                using (var file = File.Open(executable, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    createdFiles.Add(executable);
                    var buffer = new byte[64 * 1024];
                    int count;
                    while ((count = source.Read(buffer, 0, buffer.Length)) != 0)
                    {
                        CheckCancel(cancel);
                        file.Write(buffer, 0, count);
                    }
                    file.Flush(true);
                }
            }
            // Keep the verified bytes open without write or delete sharing while launching the engine.
            using (var file = File.Open(executable, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                if (Digest(file, cancel) != expected) throw Failure(HashError);
                run(() => StartEngine(executable, args));
            }
        }
        catch (IOException problem) { throw Failure(StorageError, problem); }
        catch (UnauthorizedAccessException problem) { throw Failure(StorageError, problem); }
        finally
        {
            if (created) RemoveCreatedFiles(directory, createdFiles);
        }
    }

    private static int StartEngine(string executable, string args)
    {
        try
        {
            var start = new ProcessStartInfo(executable, args) {
                UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden,
                WorkingDirectory = Path.GetDirectoryName(executable)
            };
            using (var process = Process.Start(start))
            {
                if (process == null) throw Failure(EngineError);
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch (Win32Exception problem) { throw Failure(EngineError, problem); }
    }

    private static void CheckResourceSize(Stream stream)
    {
        if (stream.Length == 0 || stream.Length > ResourceLimit) throw Failure(ResourcesError);
    }

    private static string TextResource(string name, bool optional, int limit)
    {
        using (var resource = Entry.GetManifestResourceStream(name))
        {
            if (resource == null && optional) return null;
            if (resource == null || resource.Length == 0 || resource.Length > limit) throw Failure(ResourcesError);
            using (var reader = new BinaryReader(resource))
            {
                try { return Utf8.GetString(reader.ReadBytes((int)resource.Length)).TrimEnd('\r', '\n'); }
                catch (DecoderFallbackException problem) { throw Failure(ResourcesError, problem); }
            }
        }
    }

    private static Stream RequiredResource(string name)
    {
        var resource = Entry.GetManifestResourceStream(name);
        if (resource == null) throw Failure(ResourcesError);
        return resource;
    }

    private static string HashResource(string name)
    {
        string hash = TextResource(name, false, 66);
        if (!HashPattern.IsMatch(hash)) throw Failure(ResourcesError);
        return hash;
    }

    private static string Digest(Stream stream, Func<bool> cancel)
    {
        using (var sha = SHA256.Create())
        {
            var buffer = new byte[64 * 1024];
            int count;
            while ((count = stream.Read(buffer, 0, buffer.Length)) != 0)
            {
                CheckCancel(cancel);
                sha.TransformBlock(buffer, 0, count, buffer, 0);
            }
            sha.TransformFinalBlock(new byte[0], 0, 0);
            return BitConverter.ToString(sha.Hash).Replace("-", "").ToLowerInvariant();
        }
    }

    private static string Destination(string path, bool allowLegacy = false)
    {
        try
        {
            string full = PortableApply.SetupFullPath(path);
            if (!SamePath(Path.GetFileName(full), PluginName) && !(allowLegacy && IsLegacyDestination(full)))
                throw Failure(PathError);
            PortableApply.CheckSetupDirectory(full, true);
            return full;
        }
        catch (InvalidOperationException problem) { throw Failure(PathError, problem); }
        catch (ArgumentException problem) { throw Failure(PathError, problem); }
        catch (IOException problem) { throw Failure(PathError, problem); }
        catch (UnauthorizedAccessException problem) { throw Failure(PathError, problem); }
    }

    private static bool IsLegacyDestination(string path)
    {
        return SamePath(Path.GetFileName(path), LegacyPluginName);
    }

    private static string CanonicalDestination(string selected)
    {
        return IsLegacyDestination(selected) ? Path.Combine(Path.GetDirectoryName(selected), PluginName) : selected;
    }

    private static bool Exists(string path)
    {
        try { File.GetAttributes(path); return true; }
        catch (FileNotFoundException) { return false; }
        catch (DirectoryNotFoundException) { return false; }
        catch (IOException problem) { throw Failure(PathError, problem); }
        catch (UnauthorizedAccessException problem) { throw Failure(PathError, problem); }
    }

    private static bool SamePath(string first, string second)
    {
        return string.Equals(first, second, StringComparison.OrdinalIgnoreCase);
    }

    private static bool Within(string child, string parent)
    {
        return !string.IsNullOrEmpty(parent) &&
            (SamePath(child, parent) || child.StartsWith(parent.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase));
    }

    private static void EnsureDirectory(string directory)
    {
        PortableApply.CheckSetupDirectory(directory, true);
        Directory.CreateDirectory(directory);
        PortableApply.CheckSetupDirectory(directory, false);
    }

    private static void CreateDirectoryExclusive(string path)
    {
        if (!CreateDirectoryW(path, IntPtr.Zero)) throw Failure(StorageError, new Win32Exception(Marshal.GetLastWin32Error()));
    }

    // A cancelled extract may be incomplete. Never recurse through an unverified directory.
    private static void RemoveCreatedFiles(string stage, List<string> files)
    {
        try
        {
            PortableApply.CheckSetupDirectory(stage, false);
            var parents = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string file in files)
            {
                PortableApply.CheckSetupFile(file);
                File.Delete(file);
                for (string parent = Path.GetDirectoryName(file); !SamePath(parent, stage); parent = Path.GetDirectoryName(parent))
                    parents.Add(parent);
            }
            var directories = new List<string>(parents);
            directories.Sort((a, b) => b.Length.CompareTo(a.Length));
            foreach (string parent in directories)
            {
                PortableApply.CheckSetupDirectory(parent, false);
                Directory.Delete(parent, false);
            }
            Directory.Delete(stage, false);
        }
        catch (IOException) { }
        catch (InvalidOperationException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static Version ReadVersion(string version, string code)
    {
        Version parsed;
        if (version == null || !Version.TryParse(version, out parsed) || parsed.Build < 0 || parsed.Revision >= 0 ||
            parsed.ToString() != version)
            throw Failure(code);
        return parsed;
    }

    private static void CheckCancel(Func<bool> cancel)
    {
        if (cancel()) throw new OperationCanceledException();
    }

    private static InvalidOperationException Failure(string code, Exception problem = null)
    {
        return new InvalidOperationException(code, problem);
    }
}

internal static partial class PortableApply
{
    internal static string SetupFullPath(string path)
    {
        return FullPath(path);
    }

    internal static void CheckSetupDirectory(string path, bool allowMissingParents)
    {
        for (string part = path; part != null; part = Path.GetDirectoryName(part))
        {
            var attributes = Attributes(part);
            if (attributes.HasValue)
            {
                RequirePath(part, true);
                return;
            }
            if (!allowMissingParents || Path.GetDirectoryName(part) == null)
                throw new ApplyFailure(PathError);
        }
        throw new ApplyFailure(PathError);
    }

    internal static string SetupVersion(string path)
    {
        if (!Attributes(path).HasValue) return "";
        return ReadPluginVersion(path, allowLegacy: true);
    }

    internal static void CheckSetupFile(string path)
    {
        RequirePath(path, false);
    }

    internal static bool IsSetupOwnerHash(string owner)
    {
        return string.Equals(owner, TextHash(Owner), StringComparison.OrdinalIgnoreCase);
    }
}
