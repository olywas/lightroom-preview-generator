using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

internal sealed partial class UpdateWindow : Form
{
    private const int ContentWidth = 518;
    private const string PluginDirectory = "PreviewGenerator.lrplugin";
    private static readonly Regex VersionChange = new Regex(@"\Aversion:([0-9]{1,10}\.[0-9]{1,10}\.[0-9]{1,10})?>([0-9]{1,10}\.[0-9]{1,10}\.[0-9]{1,10})\z");
    private readonly string language;
    private readonly string local;
    private readonly CultureInfo culture;
    private readonly Func<Action<string, long, long>, Func<bool>, string> operation;
    private readonly Func<string, string> inspect;
    private readonly Func<string, Action<string, long, long>, Func<bool>, string> setupOperation;
    private readonly Action ready;
    private readonly bool recoveryOnly;
    private readonly Font bodyFont;
    private readonly Font captionFont;
    private readonly Font strongFont;
    private readonly PhotoSymbol symbol;
    private readonly Font headingFont;
    private readonly Icon executableIcon;
    private readonly Color muted;
    private readonly Color accent;
    private readonly Label mode;
    private readonly Label versionLabel;
    private readonly TableLayoutPanel destination;
    private readonly TextBox path;
    private readonly ToolTip pathTip;
    private readonly Button browse;
    private readonly Button start;
    private readonly TableLayoutPanel stages;
    private readonly Label[] stageNames = new Label[3];
    private readonly Label[] stageStates = new Label[3];
    private readonly bool[] stageComplete = new bool[3];
    private readonly Label heading;
    private readonly Label detail;
    private readonly Label bytes;
    private readonly ProgressBar progress;
    private readonly TextBox diagnostic;
    private readonly InputFrame diagnosticsBox;
    private readonly Button openState;
    private readonly Button retry;
    private readonly Button cancel;
    private readonly Button close;
    private int cancelRequested;
    private bool running;
    private bool protectedPhase;
    private bool installationStateUncertain;
    private bool recoveryMode;
    private bool presetConflict;
    private string phase;
    private string installedVersion;
    private string targetVersion;
    private string targetPath;
    private string attemptPath;
    private string completedBackup;
    private string inspectionCode;
    private string inspectionDiagnostic;
    private int activeStage = -1;
    private int exitCode = 1;

    private UpdateWindow(string language, string local, string version, string initialPath,
        Func<Action<string, long, long>, Func<bool>, string> operation, Action ready, bool recovery,
        Func<string, string> inspect, Func<string, Action<string, long, long>, Func<bool>, string> setupOperation)
    {
        this.language = String.Equals(language, "pl", StringComparison.OrdinalIgnoreCase) ? "pl" : "en";
        this.local = local;
        culture = CultureInfo.GetCultureInfo(this.language == "pl" ? "pl-PL" : "en-US");
        this.operation = operation;
        this.ready = ready;
        this.inspect = inspect;
        this.setupOperation = setupOperation;
        recoveryOnly = recovery;
        recoveryMode = recoveryOnly;
        targetVersion = version;
        targetPath = initialPath;

        SuspendLayout();
        Text = "Preview Generator";
        bodyFont = new Font("Segoe UI", 10.5f);
        captionFont = new Font("Segoe UI", 9f);
        strongFont = new Font("Segoe UI Semibold", 10.5f);
        headingFont = new Font("Segoe UI Semibold", 18f);
        Font = bodyFont;
        muted = SystemInformation.HighContrast ? SystemColors.WindowText : Color.FromArgb(86,86,86);
        accent = SystemInformation.HighContrast ? SystemColors.WindowText : Color.FromArgb(0,91,170);
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = surface;
        ForeColor = SystemInformation.HighContrast ? SystemColors.WindowText : Color.FromArgb(27,27,27);
        MaximizeBox = false;
        DoubleBuffered = true;
        ResizeRedraw = true;
        executableIcon = ReadExecutableIcon();
        if (executableIcon != null) Icon = executableIcon;
        ShowIcon = executableIcon != null;
        Padding = new Padding(1,37,1,1);
        var content = new TableLayoutPanel
        {
            ColumnCount = 1, Margin = Padding.Empty,
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Dock = DockStyle.Fill
        };
        const int inset = 28;
        content.MinimumSize = new Size(ContentWidth + 2 * inset, 0);
        content.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
        var header = new TableLayoutPanel
        {
            ColumnCount = 2, AutoSize = true, Dock = DockStyle.Fill,
            Margin = new Padding(inset, 16, inset, 15)
        };
        header.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
        symbol = new PhotoSymbol();
        heading = LabelFor("phase", new Padding(0, 0, 0, 3));
        heading.Font = headingFont;
        heading.MaximumSize = new Size(ContentWidth - 82, 0);
        mode = LabelFor("mode", Padding.Empty);
        mode.Font = captionFont;
        mode.ForeColor = muted;
        versionLabel = LabelFor("version", new Padding(0, 0, 14, 0));
        versionLabel.Font = strongFont;
        versionLabel.ForeColor = accent;
        var meta = new TableLayoutPanel {
            ColumnCount = 2, Dock = DockStyle.Fill, AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink, Margin = Padding.Empty
        };
        meta.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        meta.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
        meta.Controls.Add(versionLabel,0,0);
        mode.Anchor = AnchorStyles.Left;
        meta.Controls.Add(mode,1,0);
        header.Controls.Add(symbol,0,0);
        header.SetRowSpan(symbol,2);
        header.Controls.Add(heading,1,0);
        header.Controls.Add(meta,1,1);
        header.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        header.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        destination = new TableLayoutPanel
        {
            AutoSize = true, ColumnCount = 2, Dock = DockStyle.Fill, Margin = new Padding(inset, 3, inset, 18)
        };
        destination.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        destination.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        var pathLabel = LabelFor("pathLabel", new Padding(0, 0, 0, 4));
        pathLabel.Font = strongFont;
        pathLabel.Text = Local("Folder wtyczki", "Plug-in folder");
        path = new TextBox
        {
            Name = "path", AccessibleName = pathLabel.Text, Text = initialPath ?? "",
            Anchor = AnchorStyles.Left | AnchorStyles.Right, Margin = Padding.Empty, ReadOnly = inspect == null,
            Multiline = true, WordWrap = true, ScrollBars = ScrollBars.None
        };
        pathTip = new ToolTip();
        pathTip.SetToolTip(path, path.Text);
        path.SizeChanged += delegate { FitPathHeight(); };
        path.TextChanged += delegate
        {
            pathTip.SetToolTip(path, path.Text);
            FitPathHeight();
        };
        browse = MakeButton("browse", Local("Wybierz folder…", "Browse…"), BrowseFolder);
        browse.Margin = new Padding(8, 0, 0, 0);
        destination.Controls.Add(pathLabel, 0, 0);
        destination.SetColumnSpan(pathLabel, 2);
        destination.Controls.Add(new InputFrame(path, fieldColor), 0, 1);
        destination.Controls.Add(browse, 1, 1);
        destination.Visible = inspect != null || !String.IsNullOrEmpty(initialPath);
        browse.Visible = inspect != null;

        detail = LabelFor("detail", new Padding(inset, 0, inset, 16));
        bytes = LabelFor("bytes", new Padding(inset, 7, inset, 0));
        bytes.ForeColor = muted;
        progress = new FluentProgress
        {
            Name = "progress",
            AccessibleName = Local("Postęp bieżącego etapu", "Current phase progress"),
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Height = 6,
            Maximum = 10000,
            Margin = new Padding(inset, 0, inset, 0),
            MarqueeAnimationSpeed = 30
        };
        stages = new TableLayoutPanel
        {
            Name = "stages", ColumnCount = 3, AutoSize = true, Dock = DockStyle.Fill,
            Margin = new Padding(inset, 6, inset, 14), Padding = new Padding(0, 6, 0, 2)
        };
        string[] stageTitles = { Local("Przygotowanie", "Preparation"), Local("Instalacja", "Installation"), Local("Wynik", "Result") };
        for (int step = 0; step < stageTitles.Length; step++)
        {
            stages.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 1));
            stageNames[step] = LabelFor("stage" + step, Padding.Empty);
            stageNames[step].Text = stageTitles[step];
            stageNames[step].Font = strongFont;
            stageStates[step] = LabelFor("stageStatus" + step, new Padding(0, 3, 0, 0));
            stages.Controls.Add(stageNames[step], step, 0);
            stages.Controls.Add(stageStates[step], step, 1);
        }
        diagnostic = new TextBox
        {
            Name = "diagnostic",
            AccessibleName = Local("Kod i identyfikator zdarzenia", "Error code and incident ID"),
            Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Height = 36, Font = captionFont, Multiline = true,
            ReadOnly = true, WordWrap = true, ScrollBars = ScrollBars.None
        };
        diagnosticsBox = new InputFrame(diagnostic, fieldColor) {
            Name = "diagnosticFrame", Visible = false, Margin = new Padding(inset, 2, inset, 13)
        };
        var diagnosticLabel = LabelFor("diagnosticLabel", new Padding(0,0,0,5));
        diagnosticLabel.Font = strongFont;
        diagnosticLabel.Text = diagnostic.AccessibleName;
        diagnosticsBox.SetRow(diagnostic, 1);
        diagnosticsBox.Controls.Add(diagnosticLabel, 0, 0);
        diagnostic.SizeChanged += delegate { FitFieldHeight(diagnostic, 9); };
        diagnostic.TextChanged += delegate { FitFieldHeight(diagnostic, 9); };
        diagnosticsBox.VisibleChanged += delegate { FitFieldHeight(diagnostic, 9); };
        openState = MakeButton("openState", Local("Otwórz folder stanu", "Open status folder"), OpenStateFolder);
        retry = MakeButton("retry", Local("Ponów", "Retry"), RetryAttempt);
        start = MakeButton("start", Local("Zainstaluj", "Install"), BeginSetup);
        cancel = MakeButton("cancel", Local("Anuluj", "Cancel"), RequestCancellation);
        close = MakeButton("close", Local("Zamknij", "Close"), Close);
        var buttons = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            ColumnCount = 3,
            Dock = DockStyle.Fill,
            Margin = Padding.Empty,
            BackColor = SystemInformation.HighContrast ? SystemColors.Window : Color.FromArgb(243,243,243),
            Padding = new Padding(inset,16,inset,16)
        };
        buttons.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        buttons.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        buttons.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        var actions = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = Padding.Empty };
        actions.Controls.AddRange(new Control[] { retry, start, cancel, close });
        buttons.Controls.Add(openState, 0, 0);
        buttons.Controls.Add(actions, 2, 0);
        cancel.Margin = Padding.Empty;
        close.Margin = Padding.Empty;
        openState.Margin = Padding.Empty;
        retry.Margin = new Padding(0, 0, 8, 0);
        start.Margin = new Padding(0, 0, 8, 0);

        var footerLine = new Panel
        {
            Name = "footerLine", BackColor = line, Height = 1, Dock = DockStyle.Fill, Margin = new Padding(0, 9, 0, 0)
        };
        Control[] rows = { header, detail, destination, progress, bytes, stages, diagnosticsBox, footerLine, buttons };
        for (int row = 0; row < rows.Length; row++) content.Controls.Add(rows[row], 0, row);
        Controls.Add(content);
        AddCaption();

        if (inspect == null)
        {
            ShowActivity();
            SetProgress(recoveryOnly ? "recovery" : "check", 0, 0);
        }
        else
        {
            ShowSetup();
            path.TextChanged += delegate { InspectDestination(); };
        }
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        ResumeLayout(true);
        AlignCaption();
    }

    internal static int Run(string language, Func<Action<string, long, long>, Func<bool>, string> operation, Action ready)
    {
        return Run(language, operation, ready, Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData));
    }

    internal static int Run(string language, Func<Action<string, long, long>, Func<bool>, string> operation, Action ready, string local)
    {
        return Run(language, operation, ready, local, null, false);
    }

    internal static int Run(string language, Func<Action<string, long, long>, Func<bool>, string> operation,
        Action ready, string local, string knownPath, bool recovery)
    {
        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
            throw new InvalidOperationException("LR_UPDATE_INTERNAL");
        if (operation == null) throw new ArgumentNullException("operation");
        Application.EnableVisualStyles();
        using (var window = new UpdateWindow(language, local, null, knownPath, operation, ready, recovery, null, null))
        {
            Application.Run(window);
            return window.exitCode;
        }
    }

    internal static int RunSetup(string language, string local, string version, string initialPath,
        Func<string, string> inspect, Func<string, Action<string, long, long>, Func<bool>, string> operation)
    {
        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
            throw new InvalidOperationException("LR_UPDATE_INTERNAL");
        if (inspect == null) throw new ArgumentNullException("inspect");
        if (operation == null) throw new ArgumentNullException("operation");
        Application.EnableVisualStyles();
        using (var window = new UpdateWindow(language, local, version, initialPath, null, null, false, inspect, operation))
        {
            Application.Run(window);
            return window.exitCode;
        }
    }

    protected override void OnShown(EventArgs args)
    {
        base.OnShown(args);
        FitPathHeight();
        if (inspect != null)
        {
            InspectDestination();
            path.Select(0, 0);
            if (start.Enabled) start.Focus();
            return;
        }
        try
        {
            if (ready != null) ready();
            StartAttempt();
        }
        catch (Exception error) { ShowFailure(error); }
    }

    protected override void OnFormClosing(FormClosingEventArgs args)
    {
        base.OnFormClosing(args);
        if (!running) return;
        args.Cancel = true;
        RequestCancellation();
    }

    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        if (!disposing) return;
        bodyFont.Dispose();
        captionFont.Dispose();
        strongFont.Dispose();
        headingFont.Dispose();
        pathTip.Dispose();
        if (executableIcon != null) executableIcon.Dispose();
    }

    private static Icon ReadExecutableIcon()
    {
        try { return Icon.ExtractAssociatedIcon(Application.ExecutablePath); }
        catch (ArgumentException) { return null; }
        catch (IOException) { return null; }
        catch (Win32Exception) { return null; }
    }

    private void FitPathHeight()
    {
        FitFieldHeight(path, 8);
    }

    private static void FitFieldHeight(TextBox field, int limit)
    {
        if (!field.IsHandleCreated || field.Width < 30) return;
        int lines = Math.Max(1, field.GetLineFromCharIndex(field.TextLength) + 1);
        // The native edit control can advance farther than Font.Height at high DPI.
        // Measure the actual baseline step, independent of the current scroll offset.
        int step = field.Font.Height;
        int second = lines > 1 ? field.GetFirstCharIndexFromLine(1) : -1;
        if (second > 0)
            step = Math.Max(step, field.GetPositionFromCharIndex(second).Y - field.GetPositionFromCharIndex(0).Y);
        field.Height = step * Math.Min(lines, limit) + 2;
        // Changing ScrollBars can recreate the native edit control. Never do so from
        // a SizeChanged event while the form is materializing a new handle.
        if (lines > limit && field.ScrollBars == ScrollBars.None)
            field.BeginInvoke((Action)delegate {
                if (!field.IsDisposed && field.IsHandleCreated && field.GetLineFromCharIndex(field.TextLength) >= limit)
                    field.ScrollBars = ScrollBars.Vertical;
            });
    }

    private bool FreshInstall { get { return inspect != null && installedVersion == ""; } }

    private bool Repair { get { return inspect != null && installedVersion != null && installedVersion == targetVersion; } }

    private void RefreshHeader()
    {
        if (recoveryMode) mode.Text = Local("Odzyskiwanie wtyczki", "Plug-in recovery");
        else if (FreshInstall) mode.Text = Local("Nowa instalacja", "New installation");
        else if (Repair) mode.Text = Local("Naprawa instalacji", "Repair installation");
        else if (inspect != null && installedVersion == null) mode.Text = Local("Instalator wtyczki", "Plug-in installer");
        else if (inspect != null) mode.Text = Local("Aktualizacja z instalatora", "Update from installer");
        else if (!String.IsNullOrEmpty(targetPath)) mode.Text = Local("Aktualizacja z Lightroom Classic", "Update from Lightroom Classic");
        else mode.Text = Local("Aktualizacja wtyczki", "Plug-in update");

        string version = String.IsNullOrEmpty(targetVersion) ? installedVersion : targetVersion;
        if (!String.IsNullOrEmpty(installedVersion) && !String.IsNullOrEmpty(targetVersion) && installedVersion != targetVersion)
            version = installedVersion + " → " + targetVersion;
        versionLabel.Text = Local("Wersja ", "Version ") + version;
        versionLabel.Visible = !String.IsNullOrEmpty(version);
        stageNames[1].Text = recoveryMode ? Local("Odzyskiwanie", "Recovery") :
            Repair ? Local("Naprawa", "Repair") : Local("Instalacja", "Installation");
    }

    private void ShowSetup()
    {
        exitCode = 2;
        path.ReadOnly = false;
        browse.Visible = true;
        openState.Visible = false;
        retry.Visible = false;
        close.Visible = false;
        cancel.Visible = true;
        start.Visible = true;
        start.Enabled = false;
        progress.Visible = false;
        bytes.Visible = false;
        stages.Visible = false;
        diagnosticsBox.Visible = false;
        CancelButton = cancel;
        RefreshHeader();
        ShowSetupPrompt();
    }

    private void ShowSetupPrompt()
    {
        heading.Text = FreshInstall ? Local("Zainstaluj wtyczkę", "Install the plug-in") :
            Repair ? Local("Napraw instalację wtyczki", "Repair the plug-in") :
            installedVersion == null ? Local("Wybierz folder wtyczki", "Choose the plug-in folder") :
                Local("Zaktualizuj wtyczkę", "Update the plug-in");
        detail.Text = installedVersion == null
            ? Local("Wybierz folder PreviewGenerator.lrplugin lub wskaż, gdzie go utworzyć.",
                "Choose a PreviewGenerator.lrplugin folder or specify where to create it.")
            : FreshInstall ? Local("Pliki wtyczki trafią do wybranego folderu.", "The plug-in files will be saved to the selected folder.")
            : installedVersion == "0.1.0"
                ? Local("Zachowamy kopię HayFoto.lrplugin. Nowa wersja trafi do PreviewGenerator.lrplugin w tym samym katalogu.",
                    "Setup will back up HayFoto.lrplugin and install PreviewGenerator.lrplugin in the same directory.")
                : Local("Instalator zachowa kopię poprzedniej wersji i sprawdzi nowe pliki.",
                    "Setup will keep a backup of the previous version and verify the new files.");
    }

    private void InspectDestination()
    {
        if (running || path.ReadOnly) return;
        string selection = path.Text.Trim();
        try
        {
            installedVersion = selection.Length == 0 ? null : inspect(selection);
            if (selection.Length > 0 && installedVersion == null)
                throw new InvalidOperationException("LR_UPDATE_SETUP_PATH");
            targetPath = selection;
            inspectionCode = null;
            inspectionDiagnostic = null;
            diagnosticsBox.Visible = false;
            start.Text = FreshInstall || installedVersion == null ? Local("Zainstaluj", "Install") :
                Repair ? Local("Napraw", "Repair") : Local("Aktualizuj", "Update");
            symbol.ShowState("start");
            start.Enabled = installedVersion != null;
            AcceptButton = start.Enabled ? start : null;
            RefreshHeader();
            ShowSetupPrompt();
        }
        catch (Exception error) { ShowInspectionFailure(error); }
    }

    private void ShowInspectionFailure(Exception error)
    {
        installedVersion = null;
        symbol.ShowState("error");
        start.Enabled = false;
        AcceptButton = null;
        RefreshHeader();
        ShowSetupPrompt();
        string code = ErrorCode(error);
        if (inspectionCode != code)
        {
            inspectionCode = code;
            inspectionDiagnostic = code + "\r\n" + RecordFailure("destination", code);
        }
        detail.Text = code == "LR_UPDATE_APPLY_ROLLBACK"
            ? Local("Wcześniejsza instalacja wymaga odzyskania. Uruchom ponownie ten sam instalator i użyj wskazanego przez niego folderu.",
                "An earlier installation needs recovery. Run the same installer again and use the proposed folder.")
            : PreviewGeneratorUpdate.Message(code, language) + " " +
                Local("Popraw ścieżkę lub wybierz inny folder.", "Edit the path or choose another folder.");
        diagnostic.Text = inspectionDiagnostic;
        diagnosticsBox.Visible = true;
    }

    internal static string SelectedPluginPath(string chosen)
    {
        string selection = chosen.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        // Keep a selected bundle intact so setup can verify its identity before writing.
        return selection.EndsWith(".lrplugin", StringComparison.OrdinalIgnoreCase)
            ? selection : Path.Combine(chosen, PluginDirectory);
    }

    private void BrowseFolder()
    {
        try
        {
            using (var dialog = new WindowsFolderPicker(path.Text.Trim(),
                Local("Wybierz folder wtyczki lub miejsce instalacji", "Choose the plug-in folder or installation location")))
            {
                string chosen = dialog.Select(Handle);
                if (String.IsNullOrEmpty(chosen)) return;
                path.Text = SelectedPluginPath(chosen);
            }
        }
        catch (Exception error)
        {
            if (!(error is System.Runtime.InteropServices.ExternalException) && !(error is IOException) &&
                !(error is ArgumentException) && !(error is UnauthorizedAccessException) &&
                !(error is NotSupportedException) && !(error is System.Security.SecurityException)) throw;
            const string code = "LR_UPDATE_FOLDER_DIALOG";
            diagnostic.Text = code + "\r\n" + RecordFailure("folder-picker", code);
            diagnosticsBox.Visible = true;
            detail.Text = Local("Nie udało się otworzyć wyboru folderu. Wklej ścieżkę w polu folderu wtyczki.",
                "Could not open the folder picker. Paste the path in the plug-in folder field.");
            path.Focus();
        }
    }

    private void BeginSetup()
    {
        string shownVersion = installedVersion;
        InspectDestination();
        if (!start.Enabled) return;
        if (shownVersion == installedVersion) StartAttempt();
        else detail.Text = Local("Stan folderu zmienił się. Sprawdź wersję i wybierz wyświetloną czynność.",
            "The folder has changed. Check the version and choose the action shown.");
    }

    private void RetryAttempt()
    {
        if (inspect == null) StartAttempt();
        else
        {
            ShowSetup();
            BeginSetup();
        }
    }

    private void StartAttempt()
    {
        if (running) return;
        if (inspect != null && !String.Equals(attemptPath, targetPath, StringComparison.OrdinalIgnoreCase))
            installationStateUncertain = false;
        attemptPath = targetPath;
        running = true;
        protectedPhase = false;
        recoveryMode = recoveryOnly;
        presetConflict = false;
        Volatile.Write(ref cancelRequested, 0);
        phase = null;
        Array.Clear(stageComplete, 0, stageComplete.Length);
        activeStage = -1;
        ShowActivity();
        RefreshHeader();
        SetProgress(recoveryOnly ? "recovery" : "check", 0, 0);
        Task.Run((Action)ExecuteAttempt);
    }

    private void ExecuteAttempt()
    {
        Action finish;
        try
        {
            string version = setupOperation == null ? operation(Report, IsCancellationRequested) :
                setupOperation(targetPath, Report, IsCancellationRequested);
            bool current = version != null && version.StartsWith("current:", StringComparison.Ordinal);
            if (current) version = version.Substring("current:".Length);
            if (String.IsNullOrWhiteSpace(version)) throw new InvalidOperationException("LR_UPDATE_INTERNAL");
            string backup = null;
            if (!current && !String.IsNullOrEmpty(attemptPath) && !String.IsNullOrEmpty(local) &&
                !recoveryOnly && !FreshInstall)
                backup = PortableApply.CompletedBackupDirectory(Path.Combine(local, "PreviewGeneratorUpdates"), attemptPath, version);
            finish = delegate { completedBackup = backup; ShowSuccess(version, current); };
        }
        catch (OperationCanceledException) { finish = ShowCanceled; }
        catch (Exception error) { finish = delegate { ShowFailure(error); }; }
        BeginInvoke(finish);
    }

    private void Report(string nextPhase, long done, long total)
    {
        // The worker must wait for the UI's cancellation decision before touching installed files.
        var accept = (bool)Invoke((Func<bool>)delegate
        {
            if (nextPhase == "presetConflict")
            {
                presetConflict = true;
                return true;
            }
            if (nextPhase != null && nextPhase.StartsWith("version:", StringComparison.Ordinal))
            {
                Match match = VersionChange.Match(nextPhase);
                if (match.Success && !IsCancellationRequested())
                {
                    installedVersion = match.Groups[1].Value;
                    targetVersion = match.Groups[2].Value;
                    RefreshHeader();
                }
                return true;
            }
            bool nextProtected = nextPhase == "apply" || nextPhase == "rollback" || nextPhase == "recovery" ||
                nextPhase == "setup" || nextPhase == "validated";
            if (!protectedPhase && IsCancellationRequested()) return !nextProtected;
            protectedPhase = nextProtected;
            if (nextProtected) installationStateUncertain = true;
            SetProgress(nextPhase, done, total);
            return true;
        });
        if (!accept) throw new OperationCanceledException();
    }

    private bool IsCancellationRequested()
    {
        return Volatile.Read(ref cancelRequested) != 0;
    }

    private void RequestCancellation()
    {
        if (!running)
        {
            if (start.Visible) Close();
            return;
        }
        if (protectedPhase || IsCancellationRequested()) return;
        Volatile.Write(ref cancelRequested, 1);
        cancel.Enabled = false;
        AcceptButton = null;
        CancelButton = null;
        heading.Text = Local("Anulowanie…", "Canceling…");
        detail.Text = Local("Poczekaj na zakończenie bieżącej czynności.", "Wait for the current action to finish.");
        progress.Style = ProgressBarStyle.Marquee;
        bytes.Visible = false;
    }

    private void SetProgress(string nextPhase, long done, long total)
    {
        if (phase != nextPhase)
        {
            phase = nextPhase;
            symbol.ShowState(nextPhase);
            titleClose.Enabled = !protectedPhase;
            bool recovering = recoveryOnly || nextPhase == "recovery";
            if (recoveryMode != recovering)
            {
                recoveryMode = recovering;
                RefreshHeader();
            }
            SetPhaseText(nextPhase);
            progress.Visible = nextPhase != "waiting";
            cancel.Enabled = !protectedPhase;
            CancelButton = cancel.Enabled ? cancel : null;
            int step = nextPhase == "waiting" || nextPhase == "setup" || nextPhase == "apply" ||
                nextPhase == "validated" || nextPhase == "rollback" || nextPhase == "recovery" ? 1 : 0;
            if (activeStage >= 0 && activeStage < step) stageComplete[activeStage] = true;
            activeStage = step;
            stageComplete[step] = false;
            SetStages(step, nextPhase == "waiting" ? Local("Wstrzymano", "Paused") : Local("W toku", "In progress"));
        }
        bool bytePhase = nextPhase == "download" || nextPhase == "read" || (nextPhase == "extract" && total > 0);
        bool hasTotal = bytePhase && total > 0;
        ProgressBarStyle style = hasTotal ? ProgressBarStyle.Continuous : ProgressBarStyle.Marquee;
        if (progress.Style != style) progress.Style = style;
        bytes.Visible = bytePhase;
        if (!bytePhase) return;

        string received = Math.Max(0, done).ToString("N0", culture);
        bytes.Text = hasTotal ? Math.Min(100, Math.Max(0, done * 100m / total)).ToString("0", culture) +
            "%    ·    " + received + " / " + total.ToString("N0", culture) + " B" : received + " B";
        if (hasTotal)
        {
            long completed = Math.Max(0, Math.Min(done, total));
            progress.Value = (int)(completed * (decimal)progress.Maximum / total);
        }
    }

    private void SetPhaseText(string nextPhase)
    {
        switch (nextPhase)
        {
            case "read":
                heading.Text = Local("Odczytywanie pakietu", "Reading the update package");
                detail.Text = Local("Aktualizator odczytuje pakiet zapisany w tym instalatorze.", "The updater is reading the package included in this installer.");
                break;
            case "download":
                heading.Text = Local("Pobieranie aktualizacji", "Downloading the update");
                detail.Text = Local("Pasek pokazuje postęp pobierania pakietu.", "The progress bar tracks the package download.");
                break;
            case "verify":
                heading.Text = Local("Weryfikacja pakietu", "Verifying the package");
                detail.Text = Local("Aktualizator sprawdza podpis i zgodność pobranych danych.", "The updater is checking the package signature and integrity.");
                break;
            case "extract":
                heading.Text = Local("Rozpakowywanie pakietu", "Extracting the package");
                detail.Text = Local("Instalator przygotowuje pliki wtyczki.", "The installer is preparing the plug-in files.");
                break;
            case "waiting":
                heading.Text = Local("Zamknij Lightroom Classic", "Close Lightroom Classic");
                detail.Text = Local("Zapisz pracę i zakończ generowanie podglądów. Instalacja wznowi się automatycznie po zamknięciu programu Lightroom Classic.",
                    "Save your work and finish generating previews. Installation resumes automatically after Lightroom Classic closes.");
                break;
            case "setup":
                heading.Text = Local("Instalowanie wtyczki", "Installing the plug-in");
                detail.Text = Local("Instalator zapisuje pliki wtyczki w wybranym folderze. Poczekaj na zakończenie.",
                    "The installer is saving the plug-in files to the selected folder. Wait for it to finish.");
                break;
            case "apply":
                heading.Text = Repair ? Local("Naprawianie wtyczki", "Repairing the plug-in") : Local("Instalowanie aktualizacji", "Installing the update");
                detail.Text = Local("Instalator podmienia pliki wtyczki. Poczekaj na zakończenie.", "The installer is replacing the plug-in files. Wait for it to finish.");
                break;
            case "validated":
                heading.Text = Local("Sprawdzanie instalacji", "Checking the installation");
                detail.Text = Local("Instalator sprawdza pliki w folderze wtyczki. Poczekaj na wynik.",
                    "The installer is checking the files in the plug-in folder. Wait for the result.");
                break;
            case "rollback":
                heading.Text = Local("Przywracanie poprzedniej wersji", "Restoring the previous version");
                detail.Text = Local("Aktualizator próbuje przywrócić pliki wtyczki. Poczekaj na wynik.", "The updater is attempting to restore the plug-in files. Wait for the result.");
                break;
            case "recovery":
                heading.Text = Local("Odzyskiwanie po przerwanej aktualizacji", "Recovering an interrupted update");
                detail.Text = Local("Aktualizator sprawdza pliki i zapis poprzedniej instalacji. Poczekaj na wynik.", "The updater is checking the files and the previous installation record. Wait for the result.");
                break;
            default:
                heading.Text = inspect == null ? Local("Sprawdzanie aktualizacji", "Checking for an update") :
                    Local("Przygotowywanie instalatora", "Preparing the installer");
                detail.Text = inspect == null ? Local("Aktualizator sprawdza zainstalowaną wersję i dostępny pakiet.", "The updater is checking the installed version and the available package.") :
                    Local("Instalator sprawdza wybrany folder i pakiet wtyczki.", "The installer is checking the selected folder and plug-in package.");
                break;
        }
    }

    private void SetStages(int active, string status)
    {
        for (int step = 0; step < stageStates.Length; step++)
        {
            stageStates[step].Text = step == active ? status : stageComplete[step] ? Local("Gotowe", "Complete") : "—";
            stageStates[step].ForeColor = step == active ? accent : muted;
        }
    }

    private void ShowActivity()
    {
        completedBackup = null;
        openState.Text = Local("Otwórz folder stanu", "Open status folder");
        openState.Visible = false;
        openState.Enabled = true;
        retry.Visible = false;
        close.Visible = false;
        start.Visible = false;
        browse.Visible = false;
        path.ReadOnly = true;
        cancel.Visible = true;
        progress.Visible = true;
        stages.Visible = true;
        diagnosticsBox.Visible = false;
        AcceptButton = null;
    }

    private void ShowSuccess(string version, bool current)
    {
        installationStateUncertain = false;
        if (version == "nothing" || version.StartsWith("recovered:", StringComparison.Ordinal))
        {
            recoveryMode = true;
            if (version != "nothing") targetVersion = version.Substring("recovered:".Length);
            RefreshHeader();
            heading.Text = Local("Odzyskiwanie wtyczki", "Plug-in recovery");
            detail.Text = version == "nothing"
                ? Local("Nie ma przerwanej podmiany do naprawienia. Pliki pozostały bez zmian.", "No interrupted swap requires recovery. Files were left unchanged.")
                : Local("Odzyskano wersję ", "Recovered version ") + version.Substring(10) +
                    Local(". Możesz otworzyć Lightroom Classic.", ". You can open Lightroom Classic.");
            ShowFinished(0, false);
            return;
        }
        targetVersion = version;
        RefreshHeader();
        heading.Text = current
            ? Local("Masz wersję ", "You have version ") + version
            : (Repair ? Local("Naprawiono wersję ", "Repaired version ") :
                Local("Zainstalowano wersję ", "Installed version ")) + version;
        detail.Text = current
            ? Local("Ta wersja wtyczki jest już zainstalowana.", "This plug-in version is already installed.")
            : Local("Możesz teraz otworzyć Lightroom Classic i korzystać z wtyczki.", "You can now open Lightroom Classic and use the plug-in.");
        if (!current && installedVersion == "0.1.0")
            detail.Text = Local("Otwórz Lightroom Classic. Jeśli brakuje wtyczki, dodaj PreviewGenerator.lrplugin w Menedżerze wtyczek.",
                "Open Lightroom Classic. If the plug-in is missing, add PreviewGenerator.lrplugin in Plug-in Manager.");
        if (presetConflict)
            detail.Text += "\r\n\r\n" + Local(
                "Instalator zachował istniejący preset eksportu. W oknie Eksport wybierz Eksportuj do → Preview Generator.",
                "The installer kept the existing export preset. In the Export window, choose Export To → Preview Generator.");
        ShowFinished(0, false);
        if (!String.IsNullOrEmpty(completedBackup))
        {
            openState.Text = Local("Otwórz kopię", "Open backup");
            openState.Visible = true;
        }
    }

    private void ShowCanceled()
    {
        heading.Text = FreshInstall ? Local("Instalacja anulowana", "Installation canceled") :
            Repair ? Local("Naprawa anulowana", "Repair canceled") :
            recoveryMode ? Local("Odzyskiwanie anulowane", "Recovery canceled") : Local("Aktualizacja anulowana", "Update canceled");
        detail.Text = installationStateUncertain
            ? Local("Otwórz folder stanu i sprawdź wynik tej próby, zanim uruchomisz instalator ponownie.",
                "Open the status folder to check this attempt before running the installer again.")
            : PreviousVersionStatus();
        ShowFinished(2, false);
        openState.Visible = installationStateUncertain;
    }

    private void ShowFailure(Exception error)
    {
        string code = ErrorCode(error);
        string incident = error.Data["id"] as string;
        if (incident == null || !Regex.IsMatch(incident, @"\A[A-Za-z0-9._-]{1,80}\z"))
            incident = RecordFailure(phase ?? "window-start", code);
        bool restored = Equals(error.Data["restored"], true);
        if (restored) installationStateUncertain = false;
        else if (code == "LR_UPDATE_APPLY_ROLLBACK" || code == "LR_UPDATE_APPLY_INTERRUPTED" || code == "LR_UPDATE_APPLY_BUSY")
            installationStateUncertain = true;

        heading.Text = recoveryMode ? Local("Odzyskiwanie nie powiodło się", "Recovery failed") :
            FreshInstall ? Local("Instalacja nie powiodła się", "Installation failed") :
            Repair ? Local("Naprawa nie powiodła się", "Repair failed") : Local("Aktualizacja nie powiodła się", "Update failed");
        string previous = restored && !FreshInstall
            ? Local("Przywrócono i sprawdzono poprzednią wersję wtyczki.", "The previous plug-in version has been restored and verified.")
            : PreviousVersionStatus();
        string explanation = PreviewGeneratorUpdate.Message(code, language);
        diagnostic.Text = code + "\r\n" + incident;
        if (code == "LR_UPDATE_APPLY_ROLLBACK")
        {
            if (inspect == null)
            {
                explanation = Local("Zamknij Lightroom Classic. Jeśli brakuje menu wtyczki, otwórz folder stanu i uruchom PreviewGenerator-Recovery.exe.",
                    "Close Lightroom Classic. If the plug-in menu is missing, open the status folder and run PreviewGenerator-Recovery.exe.");
                diagnostic.Text += "\r\n%LocalAppData%\\PreviewGeneratorUpdates\\PreviewGenerator-Recovery.exe";
            }
            else
            {
                explanation = Local("Nie udało się potwierdzić stanu wtyczki. Zamknij Lightroom Classic, kliknij „Ponów” lub uruchom ponownie ten sam instalator.",
                    "The plug-in state is uncertain. Close Lightroom Classic, then click Retry or run the same installer again.");
                previous = Local("Zachowaj kopię zapasową.", "Keep the backup.");
            }
        }
        bool presetRetained = code == "LR_UPDATE_SETUP_PRESET_RETAINED";
        if (code == "LR_UPDATE_SETUP_FINISH")
        {
            heading.Text = Local("Dokończ instalację", "Finish setup");
            detail.Text = explanation;
        }
        else if (presetRetained)
        {
            heading.Text = Local("Sprawdź preset eksportu", "Check the export preset");
            detail.Text = explanation;
        }
        else detail.Text = explanation + "\r\n\r\n" + previous;
        ShowFinished(1, true);
        if (presetRetained)
        {
            stageStates[1].Text = Local("Gotowe", "Complete");
            stageStates[2].Text = Local("Sprawdź preset", "Check preset");
        }
        if (presetRetained || code == "LR_UPDATE_RELEASE_CHANGED")
        {
            retry.Visible = false;
            ((FluentButton)close).Primary = true;
        }
        else
        {
            AcceptButton = retry;
            retry.Focus();
        }
    }

    private string PreviousVersionStatus()
    {
        if (FreshInstall) return installationStateUncertain
            ? Local("Nie udało się potwierdzić instalacji. Kliknij „Ponów”, aby ponownie sprawdzić folder wtyczki.",
                "Installation could not be verified. Click Retry to check the plug-in folder again.")
            : Local("Ta próba zakończyła się przed instalacją wtyczki.", "This attempt ended before installing the plug-in.");
        if (recoveryMode && !installationStateUncertain)
            return Local("Zamknij Lightroom Classic i kliknij „Ponów”, aby ponownie sprawdzić stan instalacji.",
                "Close Lightroom Classic and click Retry to check the installation again.");
        return installationStateUncertain
            ? Local("Nie udało się potwierdzić stanu wtyczki. Kliknij „Ponów”, aby sprawdzić pliki i ponowić próbę. Zachowaj kopię zapasową.",
                "The plug-in state is uncertain. Click Retry to check the files and try again. Keep the backup.")
            : Local("Ta próba zakończyła się przed podmianą poprzedniej wersji.", "This attempt ended before replacing the previous version.");
    }

    private void ShowFinished(int result, bool failed)
    {
        exitCode = result;
        titleClose.Enabled = true;
        symbol.ShowState(failed ? "error" : result == 0 ? "done" : "waiting");
        ((FluentButton)close).Primary = !failed;
        running = false;
        protectedPhase = false;
        cancel.Visible = false;
        progress.Visible = false;
        bytes.Visible = false;
        if (result == 0 && activeStage >= 0) stageComplete[activeStage] = true;
        SetStages(2, failed ? Local("Błąd", "Failed") : result == 2 ? Local("Anulowano", "Canceled") : Local("Gotowe", "Complete"));
        if (failed && !SystemInformation.HighContrast) stageStates[2].ForeColor = Color.FromArgb(179,25,35);
        if (result != 0 && activeStage >= 0)
            stageStates[activeStage].Text = Local("Przerwano", "Interrupted");
        openState.Visible = failed;
        diagnosticsBox.Visible = failed;
        retry.Visible = failed;
        close.Visible = true;
        AcceptButton = close;
        CancelButton = close;
        close.Focus();
    }

    private void OpenStateFolder()
    {
        try
        {
            if (String.IsNullOrEmpty(local)) throw new IOException();
            string state = completedBackup ?? Path.Combine(local, "PreviewGeneratorUpdates");
            if (completedBackup != null && (!Directory.Exists(state) ||
                (File.GetAttributes(state) & FileAttributes.ReparsePoint) != 0)) throw new IOException();
            using (Process.Start(new ProcessStartInfo { FileName = state, UseShellExecute = true })) { }
        }
        catch (Exception error)
        {
            if (!(error is IOException) && !(error is UnauthorizedAccessException) &&
                !(error is Win32Exception) && !(error is System.Security.SecurityException)) throw;
            bool backup = completedBackup != null;
            string code = backup ? "LR_UPDATE_BACKUP_OPEN" : "LR_UPDATE_STATE_OPEN";
            string incident = RecordFailure(backup ? "backup-folder" : "state-folder", code);
            detail.Text += "\r\n\r\n" + (backup
                ? Local("Nie udało się otworzyć kopii. Sprawdź folder .previous obok wtyczki.",
                    "Cannot open the backup. Check the .previous folder next to the plug-in.")
                : Local("Nie udało się otworzyć folderu stanu. Możesz otworzyć go ręcznie w Eksploratorze plików.",
                    "The status folder could not be opened. You can open it in File Explorer."));
            diagnostic.Text = (diagnostic.Text.Length == 0 ? "" : diagnostic.Text + "\r\n") +
                code + "\r\n" + incident + "\r\n" + (backup ? Path.GetFileName(completedBackup) : @"%LocalAppData%\PreviewGeneratorUpdates");
            diagnosticsBox.Visible = true;
            openState.Enabled = false;
        }
    }

    private string RecordFailure(string stage, string code)
    {
        string incident = Guid.NewGuid().ToString("N");
        if (!String.IsNullOrEmpty(local))
        {
            string version = targetVersion ?? installedVersion ?? typeof(UpdateWindow).Assembly.GetName().Version.ToString();
            PreviewGeneratorUpdate.Record(local, version, stage, code, incident);
        }
        return incident;
    }

    private string Local(string polish, string english)
    {
        return language == "pl" ? polish : english;
    }

    private static string ErrorCode(Exception error)
    {
        return error is InvalidOperationException && Regex.IsMatch(error.Message, @"\ALR_UPDATE_[A-Z0-9_]{1,70}\z")
            ? error.Message : "LR_UPDATE_INTERNAL";
    }

    private static Label LabelFor(string name, Padding margin)
    {
        return new Label { Name = name, AutoSize = true, MaximumSize = new Size(ContentWidth, 0), Margin = margin };
    }

    private static Button MakeButton(string name, string text, Action action)
    {
        var button = new FluentButton {
            Name = name, Text = text, AutoSize = true, Primary = name == "start" || name == "retry",
            MinimumSize = new Size(108, 34), Padding = new Padding(9, 2, 9, 2)
        };
        button.Click += delegate { action(); };
        return button;
    }
}
