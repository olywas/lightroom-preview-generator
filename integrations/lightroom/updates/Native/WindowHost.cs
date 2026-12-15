using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

internal static partial class PreviewGeneratorUpdate
{
    internal sealed class ProgressBuffer : MemoryStream
    {
        private readonly string phase;
        private readonly long size;
        private readonly Action<string,long,long> report;
        private readonly Func<bool> cancel;

        internal ProgressBuffer(string phase, long size, Action<string,long,long> report, Func<bool> cancel)
        {
            this.phase = phase;
            this.size = size;
            this.report = report;
            this.cancel = cancel;
            report(phase, 0, size);
        }

        public override void Write(byte[] buffer, int offset, int count)
        {
            if (cancel()) throw new OperationCanceledException();
            if (count > size - Length) throw new InvalidOperationException(DownloadSizeError);
            base.Write(buffer, offset, count);
            report(phase, Length, size);
        }
    }

    private static string FailureCode(Exception error)
    {
        if (Regex.IsMatch(error.Message, @"\ALR_UPDATE_[A-Z0-9_]{1,70}\z")) return error.Message;
        return error is IOException || error is UnauthorizedAccessException ? StorageError : InternalError;
    }

    // Only controlled identifiers. Do not log paths, URLs or exception text.
    internal static void Record(string local, string version, string phase, string code, string id, Exception failure = null)
    {
        try
        {
            var directory = EnsureDirectory(Path.Combine(local, "PreviewGeneratorUpdates"));
            var path = Path.Combine(directory, "update-events.jsonl");
            var previous = path + ".1";
            using (AcquireLock(Path.Combine(directory, "events.lock")))
            {
                if (PlainFileExists(path) && new FileInfo(path).Length >= 512 * 1024)
                {
                    if (PlainFileExists(previous)) File.Delete(previous);
                    File.Move(path, previous);
                }
                var entry = new { utc = DateTime.UtcNow.ToString("o"), component = "PreviewGeneratorUpdate",
                    version = version, stage = phase, code = code, id = id,
                    reason = failure == null ? null : failure.GetBaseException().GetType().Name,
                    hresult = failure == null ? 0 : failure.GetBaseException().HResult };
                File.AppendAllText(path, new JavaScriptSerializer().Serialize(entry) + Environment.NewLine, Utf8);
            }
        }
        catch (Exception) { /* A logging fault must never conceal the actual result. */ }
    }

    internal static string VisibleOperation(string local, string version, Action<string,long,long> report,
        Func<bool> cancel, Func<Action<string,long,long>, Func<bool>, Dictionary<string,object>> run)
    {
        string phase = "check";
        string id = Guid.NewGuid().ToString("N");
        try
        {
            var result = run((stage, done, total) => {
                if (cancel() && stage != "apply" && stage != "rollback" && stage != "recovery" &&
                    stage != "setup" && stage != "validated")
                    throw new OperationCanceledException();
                phase = stage;
                report(stage, done, total);
            }, cancel);
            string code = (string)result["code"];
            if (code == "LR_UPDATE_QUEUED") throw new InvalidOperationException("LR_UPDATE_APPLY_BUSY");
            if (code == "LR_UPDATE_CURRENT" || code == "LR_UPDATE_LOCAL_NEWER") return "current:" + version;
            if (code != "LR_UPDATE_INSTALLED") throw new InvalidOperationException(code);
            string installed = (string)result["version"];
            Record(local, installed, phase, code, id);
            return installed;
        }
        catch (OperationCanceledException error)
        {
            var prior = error.Data["id"] as string;
            if (prior != null && Regex.IsMatch(prior, @"\A[a-f0-9]{32}\z")) id = prior;
            Record(local, version, phase, "LR_UPDATE_APPLY_CANCELLED", id);
            throw;
        }
        catch (Exception error)
        {
            if (cancel() && (phase == "check" || phase == "download" || phase == "read" ||
                phase == "verify" || phase == "extract"))
            {
                Record(local, version, phase, "LR_UPDATE_APPLY_CANCELLED", id);
                throw new OperationCanceledException();
            }
            string code = FailureCode(error);
            var prior = error.Data["id"] as string;
            if (prior != null && Regex.IsMatch(prior, @"\A[a-f0-9]{32}\z")) id = prior;
            Record(local, version, phase, code, id, error);
            var failure = new InvalidOperationException(code, error);
            failure.Data["id"] = id;
            failure.Data["restored"] = Equals(error.Data["restored"], true);
            throw failure;
        }
    }

    private const string WindowError = "LR_UPDATE_WINDOW_START";
    private const string RecoveryFile = "PreviewGenerator-Recovery.exe";

    private static bool IsRecoveryHost()
    {
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return string.Equals(Assembly.GetEntryAssembly().Location,
            Path.Combine(local, "PreviewGeneratorUpdates", RecoveryFile), StringComparison.OrdinalIgnoreCase);
    }

    private static int RecoveryMain()
    {
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string language = System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "pl" ? "pl" : "en";
        return UpdateWindow.Run(language, (report, cancel) => {
            try { return PortableApply.WaitAndRecover(Path.Combine(local, "PreviewGeneratorUpdates"), report, cancel); }
            catch (OperationCanceledException) { throw; }
            catch (Exception problem) {
                string id = Guid.NewGuid().ToString("N");
                string code = FailureCode(problem);
                Record(local, "recovery", "recovery", code, id, problem);
                var error = new InvalidOperationException(code, problem);
                error.Data["id"] = id;
                throw error;
            }
        }, () => {}, local, null, true);
    }

    internal static void CopyHost(string source, string target, string hash)
    {
        if (PlainFileExists(target))
            using (var existing = File.OpenRead(target)) if (Hash(existing) == hash) return;
        string temporary = target + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.Copy(source, temporary, false);
            using (var copy = File.OpenRead(temporary))
                if (Hash(copy) != hash) throw new UpdateFailure(WindowError);
            PublishFile(temporary, target);
        }
        finally { DeletePending(temporary); }
    }

    // Copy only the installed, running updater. Neither a shell script nor an installer
    // from the network is launched. The window must outlive Lightroom and its pipe.
    internal static Dictionary<string,object> OpenWindow(string config, string local, string language, string approved)
    {
        if (!IsHash(approved)) throw new UpdateFailure("LR_UPDATE_APPROVAL_REQUIRED");
        if (language != "pl" && language != "en") throw new UpdateFailure("LR_UPDATE_ARGUMENTS");
        if (string.IsNullOrWhiteSpace(local)) throw new UpdateFailure(StorageError);
        try
        {
            string directory = EnsureDirectory(Path.Combine(local, "PreviewGeneratorUpdates"));
            string source = Assembly.GetEntryAssembly().Location;
            string token = Guid.NewGuid().ToString("N");
            using (var locked = File.OpenRead(source))
            {
                string hash = Hash(locked);
                string target = Path.Combine(directory, RecoveryFile);
                using (AcquireLock(Path.Combine(directory, "window-start.lock")))
                {
                    CopyHost(source, target, hash);
                    using (var copy = File.OpenRead(target))
                    {
                        if (Hash(copy) != hash) throw new UpdateFailure(WindowError);
                        string args = "-Window " + token + " " + language + " " + approved + " " +
                            Convert.ToBase64String(Utf8.GetBytes(config));
                        PortableApply.LaunchWindow(directory, target, args, token);
                    }
                }
            }
            return Reply("OK", "LR_UPDATE_WINDOW_OPEN", language);
        }
        catch (UpdateFailure) { throw; }
        catch (Exception) { throw new UpdateFailure(WindowError); }
    }

    private static int WindowMain(string[] args)
    {
        return RunWindow(args, Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Receive);
    }

    internal static int RunWindow(string[] args, string local, Action<Uri,Stream,long,int> receive)
    {
        if (args.Length != 5 || !Regex.IsMatch(args[1], @"\A[a-f0-9]{32}\z") ||
            (args[2] != "en" && args[2] != "pl") || !IsHash(args[3])) return 2;
        try
        {
            string directory = EnsureDirectory(Path.Combine(local, "PreviewGeneratorUpdates"));
            string config = Path.GetFullPath(Utf8.GetString(Convert.FromBase64String(args[4])));
            if (!config.EndsWith(@"\PreviewGenerator.lrplugin\bin\updates\Release.json", StringComparison.OrdinalIgnoreCase))
                return 2;
            var channel = ReadConfig(config);
            if (channel == null || !channel.Automatic) return 2;
            string source = Path.Combine(Path.GetDirectoryName(config), "PreviewGeneratorUpdate.exe");
            string actual = Assembly.GetEntryAssembly().Location;
            using (var original = File.OpenRead(source))
            using (var copy = File.OpenRead(actual))
            {
                string hash = Hash(original);
                if (Hash(copy) != hash || !string.Equals(actual, Path.Combine(directory,
                    RecoveryFile), StringComparison.OrdinalIgnoreCase)) return 2;
            }
            string name = @"Local\PreviewGenerator-" + args[1];
            using (var ready = EventWaitHandle.OpenExisting(name + "-ready"))
            using (var accepted = EventWaitHandle.OpenExisting(name + "-accepted"))
            {
                return UpdateWindow.Run(args[2], (report,cancel) => VisibleOperation(local,
                    channel.Installed.ToString(), report, cancel, (notify,stop) => {
                        if (!accepted.WaitOne(5000)) throw new InvalidOperationException(WindowError);
                        // A retry can follow an interrupted rename. Resolve its journal first,
                        // even if the configured folder is temporarily missing.
                        string recovered = PortableApply.WaitAndRecover(directory, notify, stop);
                        if (recovered != "nothing") {
                            string version = recovered.Substring("recovered:".Length);
                            if (version != channel.Installed.ToString()) {
                                var active = ReadConfig(config);
                                if (active == null || version != active.Installed.ToString())
                                    throw new InvalidOperationException("LR_UPDATE_APPLY_INTERRUPTED");
                                return new Dictionary<string,object> { { "code", "LR_UPDATE_INSTALLED" }, { "version", version } };
                            }
                        }
                        return Run("install", args[2], args[3], config, local, receive, notify, stop);
                    }), () => ready.Set(), local, new FileInfo(config).Directory.Parent.Parent.FullName, false);
            }
        }
        catch (Exception) { return 1; }
    }
}

internal static partial class PortableApply
{
    internal static void LaunchWindow(string directory, string target, string args, string token)
    {
        string name = @"Local\PreviewGenerator-" + token;
        using (var ready = new EventWaitHandle(false, EventResetMode.ManualReset, name + "-ready"))
        using (var accepted = new EventWaitHandle(false, EventResetMode.ManualReset, name + "-accepted"))
        {
            var command = new StringBuilder("\"" + target + "\" " + args);
            var startup = new StartupInfo { size = Marshal.SizeOf(typeof(StartupInfo)) };
            ProcessInformation process;
            // Do not open a second console. The WinForms window uses normal window visibility.
            const uint createNoConsole = 0x08000000;
            if (!CreateProcessW(target, command, IntPtr.Zero, IntPtr.Zero, false,
                    createNoConsole, IntPtr.Zero, directory, ref startup, out process))
                throw new InvalidOperationException("LR_UPDATE_WINDOW_START");
            CloseHandle(process.thread);
            try
            {
                var clock = Stopwatch.StartNew();
                while (clock.ElapsedMilliseconds < 15000)
                {
                    if (ready.WaitOne(60)) { accepted.Set(); return; }
                    if (WaitForSingleObject(process.process, 0) != 258) break;
                }
                throw new InvalidOperationException("LR_UPDATE_WINDOW_START");
            }
            finally { CloseHandle(process.process); }
        }
    }
}
