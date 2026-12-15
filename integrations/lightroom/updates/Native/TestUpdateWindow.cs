using System;
using System.ComponentModel;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

internal static class TestUpdateWindow
{
    private static string artifacts;
    private static string local;

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateDesktop(string name, IntPtr device, IntPtr devmode,
        uint flags, uint access, IntPtr attributes);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetThreadDesktop(IntPtr desktop);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool CloseDesktop(IntPtr desktop);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessage(IntPtr handle, int msg, IntPtr wp, IntPtr lp);

    [DllImport("user32.dll")]
    private static extern IntPtr GetSystemMenu(IntPtr handle, bool revert);

    [STAThread]
    private static int Main(string[] args)
    {
        artifacts = args.Length == 0 ? null : Path.GetFullPath(args[0]);
        local = Path.Combine(artifacts ?? AppDomain.CurrentDomain.BaseDirectory, "local-" + Guid.NewGuid().ToString("N"));
        IntPtr desktop = CreateDesktop("PreviewGeneratorTests-" + Guid.NewGuid().ToString("N"),
            IntPtr.Zero, IntPtr.Zero, 0, 0x01ff, IntPtr.Zero);
        if (desktop == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());

        // Only this test thread opens windows here. The desktop is never activated.
        Exception failure = null;
        var thread = new Thread(delegate()
        {
            try
            {
                if (!SetThreadDesktop(desktop)) throw new Win32Exception(Marshal.GetLastWin32Error());
                using (var picker = new WindowsFolderPicker(AppDomain.CurrentDomain.BaseDirectory, "Fixture"))
                    Assert((picker.Options & 0x60) == 0x60, "Use a system folder dialog restricted to file system entries.");
                ShowsProgressAndProtectsChanges();
                CancelsViaButtonAndWindowClose();
                CancellationWinsBeforeApplyStarts();
                ShowsFailureAndRetries();
                OnlyClaimsVerifiedRestoration();
                ShowsAlreadyCurrent();
                DoesNotRetryAnExpiredApproval();
                ReportsVersionsAndMeasuredExtraction();
                SelectsInstallUpdateAndRepair();
                FreshInstallationIsProtectedAndReportsAnAccurateFailure();
                ReportsFreshSuccess();
                ReportsPreservedPresetAsASuccess();
                ReportsManualPresetImportAndPresetRollback();
                RestartsStandaloneSetupForPendingRecovery();
                RechecksConsentWhenTheDestinationChanges();
                ShowsRecoveryInTheSameWindow();
            }
            catch (Exception error) { failure = error; }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.IsBackground = true;
        thread.Start();
        if (!thread.Join(TimeSpan.FromSeconds(35)))
        {
            Console.Error.WriteLine("Updater window test timed out.");
            return 1;
        }
        CloseDesktop(desktop);
        if (failure != null)
        {
            Console.Error.WriteLine(failure);
            return 1;
        }
        Console.WriteLine("PASS: PL/EN setup, update, repair, recovery, destination consent, byte progress, protected phases, cancellation, retry and diagnostics.");
        return 0;
    }

    private static void ShowsProgressAndProtectsChanges()
    {
        int uiThread = Thread.CurrentThread.ManagedThreadId;
        int result = Run("pl", (form, report, cancel) =>
        {
            Assert(uiThread != Thread.CurrentThread.ManagedThreadId, "The operation ran on the window thread.");
            report("download", 4096, 16384);
            // Let the themed progress control finish rendering the reported value.
            Thread.Sleep(400);
            OnUi(form, delegate
            {
                var bar = Find<ProgressBar>(form, "progress");
                Assert(bar.Style == ProgressBarStyle.Continuous && bar.Value * 4 == bar.Maximum,
                    "A download of one quarter must show one quarter of the progress bar.");
                string bytes = Find<Label>(form, "bytes").Text;
                Assert(bytes.Contains("096") && bytes.Contains("384"), "Actual downloaded and total bytes must be visible.");
                Capture(form, "01-pobieranie-pl");
            });

            foreach (string phase in new[] { "check", "verify", "extract", "waiting", "apply", "rollback", "recovery" })
            {
                report(phase, 1, phase == "extract" ? 0 : 2);
                OnUi(form, delegate
                {
                    Assert(Find<ProgressBar>(form, "progress").Style == ProgressBarStyle.Marquee,
                        phase + " must have indeterminate progress.");
                    Assert(!Find<Label>(form, "bytes").Visible, phase + " must not show a byte count.");
                    if (phase == "waiting")
                    {
                        string hint = Find<Label>(form, "detail").Text;
                        Assert(hint.Contains("Lightroom Classic") && hint.Contains("automatycznie"),
                            "Waiting must explain what to close and that the update resumes automatically.");
                        Capture(form, "02-oczekiwanie-pl");
                    }
                    if (phase == "apply" || phase == "rollback" || phase == "recovery")
                    {
                        Assert(!Find<Button>(form, "cancel").Enabled, phase + " must disable cancellation synchronously.");
                        Find<Button>(form, "titleClose").PerformClick();
                        form.Close();
                        Assert(form.Visible, phase + " must block window closure.");
                    }
                });
                Assert(!cancel(), phase + " must not accept a cancellation from the blocked close.");
            }
            return "1.7.0";
        }, form =>
        {
            Assert(Find<Label>(form, "phase").Text.Contains("1.7.0"), "The success screen must name the installed release.");
            Capture(form, "03-gotowe-pl");
        });
        Assert(result == 0, "Successful updates must return zero.");
    }

    private static void CancelsViaButtonAndWindowClose()
    {
        foreach (bool useClose in new[] { false, true })
        {
            int result = Run("en", (form, report, cancel) =>
            {
                report("waiting", 0, 0);
                OnUi(form, delegate
                {
                    if (useClose) Find<Button>(form, "titleClose").PerformClick();
                    else Find<Button>(form, "cancel").PerformClick();
                    Assert(form.Visible, "Cancellation must keep the window visible while the worker cleans up.");
                });
                Assert(cancel(), "Both the Cancel button and window close must request cancellation before apply.");
                throw new OperationCanceledException();
            }, form => Assert(Find<Label>(form, "phase").Text.Contains("canceled"),
                "Cancellation must remain visible as a final state."));
            Assert(result == 2, "Cancellation must be reported separately from success and error.");
        }
    }

    private static void CancellationWinsBeforeApplyStarts()
    {
        bool applyStarted = false;
        int result = Run("en", (form, report, cancel) =>
        {
            report("read", 1024, 4096);
            Thread.Sleep(400);
            OnUi(form, delegate
            {
                Assert(Find<Label>(form, "phase").Text.Contains("Reading"), "A local package must be shown as reading.");
                Assert(Find<Label>(form, "bytes").Visible, "A known local package size must use byte progress.");
                Capture(form, "04-reading-en");
                Find<Button>(form, "cancel").PerformClick();
            });
            report("apply", 0, 0);
            applyStarted = true;
            return "1.7.0";
        }, delegate { });
        Assert(!applyStarted && result == 2, "Cancellation accepted just before apply must stop the protected action.");
    }

    private static void ShowsFailureAndRetries()
    {
        const string incident = "1234567890abcdef1234567890abcdef";
        int attempts = 0;
        int result = Run("en", (form, report, cancel) =>
        {
            if (++attempts > 1) return "current:1.6.0";
            report("download", 1024, 0);
            OnUi(form, delegate
            {
                Assert(Find<ProgressBar>(form, "progress").Style == ProgressBarStyle.Marquee,
                    "An unknown package size must not imply a percentage.");
                Assert(Find<Label>(form, "bytes").Visible, "The actual bytes received are still known.");
            });
            var error = new InvalidOperationException("LR_UPDATE_NETWORK");
            error.Data["id"] = incident;
            throw error;
        }, form =>
        {
            if (attempts != 1) return;
            string detail = Find<Label>(form, "detail").Text;
            Assert(detail.Contains(PreviewGeneratorUpdate.Message("LR_UPDATE_NETWORK", "en")),
                "An update failure must display the matching localized explanation.");
            Assert(detail.Contains("previous version"), "A failure before apply must explain what happened to the previous version.");
            var diagnostic = Find<TextBox>(form, "diagnostic");
            Assert(diagnostic.ReadOnly && diagnostic.Visible && diagnostic.Text.Contains("LR_UPDATE_NETWORK") &&
                diagnostic.Text.Contains(incident), "The error code and original incident ID must be copyable.");
            Assert(Find<Button>(form, "openState").Visible, "The diagnostic folder action must be available.");
            Capture(form, "05-error-en");
            Find<Button>(form, "retry").PerformClick();
        });
        Assert(result == 0 && attempts == 2, "Retry must run exactly one new attempt in the same window.");
    }

    private static void OnlyClaimsVerifiedRestoration()
    {
        foreach (bool restored in new[] { false, true })
        {
            int result = Run("pl", (form, report, cancel) =>
            {
                report("rollback", 0, 0);
                var error = new InvalidOperationException("LR_UPDATE_APPLY_SWAP");
                if (restored) error.Data["restored"] = true;
                throw error;
            }, form =>
            {
                string detail = Find<Label>(form, "detail").Text;
                Assert(restored ? detail.Contains("Przywrócono") : detail.Contains("Nie udało się potwierdzić"),
                    "The failure summary must distinguish confirmed restoration from an uncertain state.");
                string incident = Find<TextBox>(form, "diagnostic").Text.Split(new[] { '\r', '\n' },
                    StringSplitOptions.RemoveEmptyEntries)[1];
                Assert(Find<Label>(form, "diagnosticLabel").Text.Contains("Kod"), "The diagnostic field needs a label.");
                Assert(incident.Length == 32, "A missing incident ID needs a generated fallback.");
                string log = File.ReadAllText(Path.Combine(local, "PreviewGeneratorUpdates", "update-events.jsonl"));
                Assert(log.Contains(incident) && log.Contains("LR_UPDATE_APPLY_SWAP"),
                    "The generated incident and its error code must also be available in the status log.");
                if (!restored) {
                    Assert(detail.Contains("Ponów"), "An uncertain result must explain what Retry does.");
                    Capture(form, "06-niepotwierdzony-stan-pl");
                }
            });
            Assert(result == 1, "A failed update must remain a failure after acknowledgment.");
        }
    }

    private static void ShowsAlreadyCurrent()
    {
        int result = Run("en", (form, report, cancel) => "current:1.7.0", form =>
        {
            Assert(Find<Label>(form, "phase").Text.Contains("1.7.0") &&
                Find<Label>(form, "detail").Text.Contains("already"),
                "Already-current operations must be distinguishable from an installation.");
        });
        Assert(result == 0, "Already-current is a successful outcome.");
    }

    private static void DoesNotRetryAnExpiredApproval()
    {
        int result = Run("en", (form, report, cancel) =>
        {
            throw new InvalidOperationException("LR_UPDATE_RELEASE_CHANGED");
        }, form =>
        {
            var retry = Find<Button>(form, "retry");
            Assert(!retry.Visible || !retry.Enabled, "An expired release approval must not offer a retry with the old hash.");
        });
        Assert(result == 1, "A changed release must end without installing anything.");
    }

    private static void ReportsVersionsAndMeasuredExtraction()
    {
        int result = Run("en", (form, report, cancel) =>
        {
            report("extract", 8192, 16384);
            OnUi(form, delegate
            {
                var bar = Find<ProgressBar>(form, "progress");
                Assert(bar.Style == ProgressBarStyle.Continuous && bar.Value * 2 == bar.Maximum &&
                    Find<Label>(form, "bytes").Text.Contains("8,192 / 16,384 B"),
                    "Extraction with a known size must display real bytes and a determinate bar.");
            });
            report("version:1.6.0>1.8.1", 0, 0);
            Thread.Sleep(900); // Win32 animates a newly assigned progress value before DrawToBitmap can capture it.
            OnUi(form, delegate
            {
                Assert(Find<Label>(form, "version").Text.Contains("1.6.0") &&
                    Find<Label>(form, "version").Text.Contains("1.8.1"), "Both release numbers must be visible.");
                Assert(Find<Label>(form, "mode").Text.Contains("Lightroom Classic") &&
                    Find<TextBox>(form, "path").Visible && Find<TextBox>(form, "path").ReadOnly,
                    "An update already approved in Lightroom must show its origin and destination without presenting a second decision.");
                Assert(Find<Label>(form, "phase").Text.Contains("Extracting") &&
                    Find<ProgressBar>(form, "progress").Value == 5000,
                    "Updating the version header must preserve the active phase and byte count.");
                Capture(form, "07-extracting-en");
            });
            return "1.8.1";
        }, delegate { }, @"C:\Lightroom\Modules\PreviewGenerator.lrplugin");
        Assert(result == 0, "The extraction scenario must succeed.");
    }

    private static void SelectsInstallUpdateAndRepair()
    {
        string target = @"C:\Przykładowy katalog\" + new string('a', 130) + @"\PreviewGenerator.lrplugin";
        const string existing = @"C:\Wtyczki\PreviewGenerator.lrplugin";
        const string legacy = @"C:\Wtyczki\HayFoto.lrplugin";
        Assert(UpdateWindow.SelectedPluginPath(@"C:\Wtyczki") == existing &&
            UpdateWindow.SelectedPluginPath(legacy + @"\") == legacy &&
            UpdateWindow.SelectedPluginPath(existing) == existing &&
            UpdateWindow.SelectedPluginPath(@"C:\Wtyczki\Other.lrplugin") == @"C:\Wtyczki\Other.lrplugin",
            "The folder picker must never nest the plug-in in another plug-in.");
        const string sameRelease = @"C:\Alternatywny katalog\PreviewGenerator.lrplugin";
        int operations = 0;
        Form window = null;
        int result = RunSetup("pl", "1.8.1", target,
            path =>
            {
                if (path == target) return "";
                if (path == existing) return "1.6.0";
                if (path == legacy) return "0.1.0";
                if (path == @"C:\Konflikt\HayFoto.lrplugin")
                    throw new InvalidOperationException("LR_UPDATE_SETUP_LEGACY_CONFLICT");
                if (path == sameRelease) return "1.8.1";
                if (path == @"C:\Odzysk\PreviewGenerator.lrplugin")
                    throw new InvalidOperationException("LR_UPDATE_APPLY_ROLLBACK");
                throw new InvalidOperationException("LR_UPDATE_APPLY_PATH");
            }, (path, report, cancel) =>
            {
                Assert(path == existing, "The approved path must be the one passed to the operation.");
                operations++;
                report("waiting", 0, 0);
                OnUi(window, delegate
                {
                    Assert(Find<Label>(window, "detail").Text.Contains("automatycznie"),
                        "Waiting must explain automatic continuation without any additional decision.");
                    Capture(window, "10-aktualizacja-czeka-pl");
                });
                report("apply", 0, 0);
                report("validated", 0, 0);
                return "1.8.1";
            }, form =>
            {
                window = form;
                Assert(operations == 0, "Setup must wait for one clear approval before changing the installation.");
                var path = Find<TextBox>(form, "path");
                var start = Find<Button>(form, "start");
                Assert(path.Text == target && start.Text == "Zainstaluj", "A fresh path must offer installation.");
                Assert(path.GetPositionFromCharIndex(path.TextLength - 1).Y + path.Font.Height <= path.ClientSize.Height,
                    "The representative long path must show its final folder name in the field.");
                Assert(path.Text == target, "The complete path must be available to copy.");
                Capture(form, "08-instalacja-pl");
                path.Text = @"C:\Obcy folder";
                Assert(!start.Enabled, "An invalid destination must block continuing.");
                path.Text = @"C:\Odzysk\PreviewGenerator.lrplugin";
                Assert(!start.Enabled && !Find<Label>(form, "detail").Text.Contains("Recovery.exe"),
                    "An interrupted standalone setup must not require a separate recovery executable.");
                path.Text = @"C:\Konflikt\HayFoto.lrplugin";
                Assert(!start.Enabled && Find<Label>(form, "detail").Text.Contains("PreviewGenerator.lrplugin"),
                    "A second installation must be identified before any changes.");
                path.Text = legacy;
                Assert(start.Enabled && start.Text == "Aktualizuj" &&
                    Find<Label>(form, "detail").Text.Contains("HayFoto") &&
                    Find<Label>(form, "detail").Text.Contains("PreviewGenerator.lrplugin"),
                    "Explain the migration before approval.");
                Capture(form, "08a-migracja-pl");
                path.Text = sameRelease;
                Assert(start.Enabled && start.Text == "Napraw", "The same release must offer repair.");
                path.Text = existing;
                Assert(start.Enabled && start.Text == "Aktualizuj" &&
                    Find<Label>(form, "version").Text.Contains("1.6.0"), "An older release must offer update.");
                var title = form.PointToScreen(new Point(120,14));
                var hit = SendMessage(form.Handle, 0x84, IntPtr.Zero,
                    new IntPtr((title.X & 0xffff) | ((title.Y & 0xffff) << 16)));
                Assert(hit.ToInt32() == 2, "The upper strip must be a draggable title bar.");
                Assert(GetSystemMenu(form.Handle, false) != IntPtr.Zero, "A system menu is required.");
                Assert(Find<Button>(form,"titleClose").TabStop && Find<Button>(form,"titleMinimize").TabStop,
                    "Allow keyboard access to the caption buttons.");
                Find<Button>(form, "titleMinimize").PerformClick();
                Assert(form.WindowState == FormWindowState.Minimized, "Title button must minimize setup.");
                form.WindowState = FormWindowState.Normal;
                VerifyLayout(form);
                Capture(form, "09-aktualizacja-pl");
                start.PerformClick();
            }, form => Capture(form, "11-aktualizacja-gotowa-pl"));
        Assert(result == 0 && operations == 1, "Setup must complete with one approval and one operation.");
    }

    private static void FreshInstallationIsProtectedAndReportsAnAccurateFailure()
    {
        Form window = null;
        int result = RunSetup("en", "1.8.1", @"C:\Modules\PreviewGenerator.lrplugin", path => "",
            (path, report, cancel) =>
            {
                foreach (string phase in new[] { "setup", "validated" })
                {
                    report(phase, 0, 0);
                    OnUi(window, delegate
                    {
                        Assert(!Find<Button>(window, "cancel").Enabled, phase + " must be protected.");
                        window.Close();
                        Assert(window.Visible, phase + " must block window closure.");
                    });
                    Assert(!cancel(), phase + " accepted cancellation.");
                }
                throw new InvalidOperationException("LR_UPDATE_SETUP_ENGINE");
            }, form =>
            {
                window = form;
                Capture(form, "12-install-en");
                Find<Button>(form, "start").PerformClick();
            }, form =>
            {
                Assert(Find<Label>(form, "phase").Text.Contains("Installation failed") &&
                    !Find<Label>(form, "detail").Text.Contains("previous version"),
                    "A fresh installation failure must never claim it replaced a previous version.");
                Capture(form, "13-install-error-en");
            });
        Assert(result == 1, "A failed installation must return one.");
    }

    private static void ReportsFreshSuccess()
    {
        int result = RunSetup("en", "1.8.1", @"C:\Modules\PreviewGenerator.lrplugin", path => "",
            (path, report, cancel) =>
            {
                report("setup", 0, 0);
                report("validated", 0, 0);
                return "1.8.1";
            }, form => Find<Button>(form, "start").PerformClick(), form =>
            {
                Assert(Find<Label>(form, "mode").Text.Contains("New installation") &&
                    Find<Label>(form, "phase").Text.Contains("Installed version 1.8.1") &&
                    !Find<Label>(form, "detail").Text.Contains("previous version"),
                    "Installing for the first time must identify the installed release and avoid replacement language.");
                Capture(form, "17-install-done-en");
            });
        Assert(result == 0, "A fresh installation must finish successfully.");
    }

    private static void ReportsPreservedPresetAsASuccess()
    {
        foreach (string language in new[] { "pl", "en" })
        {
            int result = RunSetup(language, "1.8.1", @"C:\Modules\PreviewGenerator.lrplugin", path => "",
                (path, report, cancel) =>
                {
                    report("setup", 0, 0);
                    report("presetConflict", 0, 0);
                    report("validated", 0, 0);
                    return "1.8.1";
                }, form => Find<Button>(form, "start").PerformClick(), form =>
                {
                    string detail = Find<Label>(form, "detail").Text;
                    Assert(detail.Contains(language == "pl" ? "zachował istniejący preset" : "kept the existing export preset") &&
                        detail.Contains(language == "pl" ? "Eksportuj do → Preview Generator" : "Export To → Preview Generator") &&
                        !Find<TextBox>(form, "diagnostic").Visible,
                        "A preserved preset needs a localized instruction alongside success, with no error diagnostics.");
                    Capture(form, "18-preset-" + language);
                });
            Assert(result == 0, "A preserved preset must not change the setup exit code.");
        }
    }

    private static void RestartsStandaloneSetupForPendingRecovery()
    {
        int result = RunSetup("en", "1.8.1", @"C:\Modules\PreviewGenerator.lrplugin", path => "1.6.0",
            (path, report, cancel) => { throw new InvalidOperationException("LR_UPDATE_APPLY_ROLLBACK"); },
            form => Find<Button>(form, "start").PerformClick(), form =>
            {
                string detail = Find<Label>(form, "detail").Text;
                Assert(detail.Contains("Retry") && detail.Contains("same installer") && !detail.Contains("Recovery.exe"),
                    "Standalone setup must explain recovery without assuming the separate recovery executable is installed.");
            });
        Assert(result == 1, "A pending recovery error must return one.");
    }

    private static void ReportsManualPresetImportAndPresetRollback()
    {
        foreach (bool retained in new[] { false, true })
        {
            int result = RunSetup("en", "1.8.1", @"C:\Modules\PreviewGenerator.lrplugin", path => "",
                (path, report, cancel) =>
                {
                    report("setup", 0, 0);
                    throw new InvalidOperationException(retained ? "LR_UPDATE_SETUP_PRESET_RETAINED" : "LR_UPDATE_SETUP_PRESET");
                }, form => Find<Button>(form, "start").PerformClick(), form =>
                {
                    var retry = Find<Button>(form, "retry");
                    string heading = Find<Label>(form, "phase").Text;
                    Assert(retained ? !retry.Visible && heading.Contains("Check the export preset") :
                        retry.Visible && heading.Contains("Installation failed"),
                        "A validated plug-in that needs manual preset import must be distinguished from an installation failure.");
                });
            Assert(result == 1, "Both preset errors must signal an incomplete setup operation.");
        }
    }

    private static void RechecksConsentWhenTheDestinationChanges()
    {
        string actualVersion = "";
        int operations = 0;
        int result = RunSetup("en", "1.8.1", @"C:\Modules\PreviewGenerator.lrplugin", path => actualVersion,
            (path, report, cancel) => { operations++; return "1.8.1"; }, form =>
            {
                var button = Find<Button>(form, "start");
                Assert(button.Text == "Install", "The initial destination is empty.");
                actualVersion = "1.8.1";
                button.PerformClick();
                Assert(operations == 0 && button.Visible && button.Text == "Repair",
                    "Installing must not authorize repairing a newly appeared installation.");
                Capture(form, "14-repair-en");
                button.PerformClick();
            }, form => Assert(Find<Label>(form, "phase").Text.Contains("Repaired"), "Repair needs its own success wording."));
        Assert(result == 0 && operations == 1, "Only the explicitly selected repair must run.");
    }

    private static void ShowsRecoveryInTheSameWindow()
    {
        int result = Run("pl", (form, report, cancel) =>
        {
            report("recovery", 0, 0);
            OnUi(form, delegate
            {
                Assert(Find<Label>(form, "mode").Text.Contains("Odzyskiwanie"), "The header must identify recovery.");
                Assert(!Find<TextBox>(form, "path").Visible, "Recovery must not require a separate installation selection.");
                Capture(form, "15-odzyskiwanie-pl");
            });
            return "recovered:1.8.1";
        }, form =>
        {
            Assert(Find<Label>(form, "version").Text.Contains("1.8.1") &&
                Find<Label>(form, "detail").Text.Contains("Odzyskano"), "Recovery must report the recovered version.");
            Capture(form, "16-odzyskano-pl");
        }, null, true);
        Assert(result == 0, "Recovery success must return zero.");
    }

    private static int RunSetup(string language, string version, string path, Func<string, string> inspect,
        Func<string, Action<string, long, long>, Func<bool>, string> operation, Action<Form> begin, Action<Form> terminal)
    {
        bool started = false;
        Exception assertion = null;
        using (var timer = new System.Windows.Forms.Timer { Interval = 30 })
        {
            timer.Tick += delegate
            {
                var form = Application.OpenForms.Count == 0 ? null : Application.OpenForms[0];
                if (form == null || !form.Visible) return;
                try
                {
                    if (!started)
                    {
                        started = true;
                        begin(form);
                    }
                    else if (Find<Button>(form, "close").Visible)
                    {
                        terminal(form);
                        form.Close();
                    }
                }
                catch (Exception error) { assertion = error; form.Close(); }
            };
            timer.Start();
            int result = UpdateWindow.RunSetup(language, local, version, path, inspect, operation);
            if (assertion != null) throw assertion;
            return result;
        }
    }

    private static int Run(string language, Func<Form, Action<string, long, long>, Func<bool>, string> operation,
        Action<Form> terminal, string knownPath = null, bool recovery = false)
    {
        Form form = null;
        Exception assertion = null;
        var readyCalls = 0;
        using (var timer = new System.Windows.Forms.Timer { Interval = 30 })
        {
            timer.Tick += delegate
            {
                if (!Find<Button>(form, "close").Visible) return;
                try { terminal(form); }
                catch (Exception error) { if (assertion == null) assertion = error; }
                if (Find<Button>(form, "close").Visible) form.Close();
            };
            Func<Action<string, long, long>, Func<bool>, string> work = (report, cancel) =>
            {
                try
                {
                    Assert(readyCalls == 1, "The ready callback must precede the worker and run once.");
                    return operation(form, report, cancel);
                }
                catch (Exception error)
                {
                    if (!(error is OperationCanceledException) && !(error is InvalidOperationException)) assertion = error;
                    throw;
                }
            };
            Action onReady = delegate
            {
                readyCalls++;
                form = Application.OpenForms[0];
                Assert(form.Visible, "The ready callback must follow the first display of the form.");
                timer.Start();
            };
            int result = knownPath == null && !recovery ? UpdateWindow.Run(language, work, onReady, local) :
                UpdateWindow.Run(language, work, onReady, local, knownPath, recovery);
            if (assertion != null) throw assertion;
            return result;
        }
    }

    private static T Find<T>(Control parent, string name) where T : Control
    {
        var found = parent.Controls.Find(name, true);
        Assert(found.Length == 1 && found[0] is T, "The test could not find a unique " + name + " control.");
        return (T)found[0];
    }

    private static void OnUi(Form form, Action action)
    {
        form.Invoke(action);
    }

    private static void Capture(Form form, string name)
    {
        Assert(form.FormBorderStyle == FormBorderStyle.None, "The classic dialog frame is still active.");
        Assert(Find<Button>(form, "titleClose").AccessibleName.Length > 0 &&
            Find<Button>(form, "titleMinimize").AccessibleName.Length > 0, "Missing accessible title bar commands.");
        Assert(form.Font.SizeInPoints >= 10 && Find<Label>(form, "phase").Font.SizeInPoints >= 17,
            "The Windows 11 type hierarchy must be legible.");
        Assert(Find<ProgressBar>(form, "progress").GetType().Name == "FluentProgress" &&
            Find<Button>(form, "start").GetType().Name == "FluentButton", "Classic controls are still visible.");
        VerifyLayout(form);
        if (artifacts == null) return;
        Directory.CreateDirectory(artifacts);
        using (var bitmap = new Bitmap(form.Width, form.Height))
        {
            form.DrawToBitmap(bitmap, new Rectangle(0, 0, bitmap.Width, bitmap.Height));
            bitmap.Save(Path.Combine(artifacts, name + ".png"), ImageFormat.Png);
        }
    }

    private static void VerifyLayout(Control parent)
    {
        foreach (Control control in parent.Controls)
        {
            if (!control.Visible) continue;
            Assert(parent.ClientRectangle.Contains(control.Bounds), control.Name + " extends outside its container.");
            VerifyLayout(control);
        }
    }

    private static void Assert(bool condition, string message)
    {
        if (!condition) throw new ApplicationException(message);
    }
}
