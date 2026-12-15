// Compiled separately, only for upgrading a known legacy installation.
// The current profile, paths and signed resources are supplied by the release build.
#if PG_TRANSITION
using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

internal static class Transition
{
    private static readonly Assembly Entry = Assembly.GetExecutingAssembly();

    private static void Embedded(Uri address, Stream output, long limit, int timeout)
    {
        string name = Path.GetFileName(address.AbsolutePath);
        using (var input = Entry.GetManifestResourceStream(name))
        {
            if (input == null || input.Length > limit) throw new InvalidOperationException("LR_UPDATE_BUNDLE_MISMATCH");
            input.CopyTo(output);
        }
    }

    private static string Target()
    {
        using (var file = Entry.GetManifestResourceStream("target.txt"))
        using (var reader = new StreamReader(file, Encoding.UTF8, true))
            return Path.GetFullPath(reader.ReadToEnd().Trim());
    }

    internal static Dictionary<string, object> Start(string plugin, string local,
        Action<string,long,long> report, Func<bool> cancel)
    {
        var state = Path.Combine(local, "PreviewGeneratorUpdates");
        // Recovery can be necessary even if there is no directory at the original path.
        if (cancel()) throw new OperationCanceledException();
        if (Directory.Exists(state)) PortableApply.RecoverOnly(state, report);
        var last = PortableApply.ReadApplyStatus(state);
        if (last != null && last.ContainsKey("descriptor") && Equals(last["status"], "ERROR"))
            throw new InvalidOperationException("LR_UPDATE_APPLY_ROLLBACK");
        var config = Path.Combine(plugin, @"bin\updates\Release.json");
        if (!File.Exists(config)) throw new InvalidOperationException("LR_UPDATE_APPLY_PATH");
        var check = PreviewGeneratorUpdate.Run("check", "pl", null, config, local, Embedded, report, cancel);
        if (!Equals(check["status"], "UPDATE")) return check;
        return PreviewGeneratorUpdate.Run("install", "pl", (string)check["release"], config, local, Embedded, report, cancel);
    }

    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Length != 0) return 2;
        try
        {
            string target = Target();
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string version;
            using (var file = Entry.GetManifestResourceStream("version.txt"))
            using (var reader = new StreamReader(file, Encoding.UTF8, true))
                version = reader.ReadToEnd().Trim();
            return UpdateWindow.Run("pl", (report,cancel) =>
                PreviewGeneratorUpdate.VisibleOperation(local, version, report, cancel,
                    (notify,stop) => Start(target, local, notify, stop)), () => {});
        }
        catch (Exception e)
        {
            string code = Regex.IsMatch(e.Message, @"\ALR_UPDATE_[A-Z0-9_]{1,70}\z") ? e.Message : "LR_UPDATE_WINDOW_START";
            string id = Guid.NewGuid().ToString("N");
            MessageBox.Show(PreviewGeneratorUpdate.Message(code, "pl") + "\n\n" + code + " / " + id,
                "Preview Generator", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
#endif
