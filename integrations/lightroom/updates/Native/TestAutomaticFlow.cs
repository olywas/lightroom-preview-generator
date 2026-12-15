// Isolated integration fixture. Substitutes the network and WinForms surface only.
// The real two-process handshake, CMS, byte progress, extraction and swap run here.
using System;
using System.IO;
using System.Reflection;
using System.Collections.Generic;
using System.Threading;
using System.Diagnostics;

internal static class TestAutomaticFlow
{
    internal static string Root;
    private static void Receive(Uri uri, Stream output, long limit, int timeout)
    {
        string name = Path.GetFileName(uri.AbsolutePath);
        if (!name.EndsWith(".p7m")) throw new Exception("Unexpected URL");
        var bytes = File.ReadAllBytes(Path.Combine(Root, name));
        if (bytes.Length > limit) throw new Exception("Oversized package");
        for (int i = 0; i < bytes.Length; i += 65536)
            output.Write(bytes, i, Math.Min(bytes.Length - i, 65536));
    }
    private static int Main(string[] args)
    {
        bool window = args.Length == 5 && args[0] == "-Window";
        if (!window && (args.Length != 2 || args[0] != "fixture")) return 2;
        Root = window ? Directory.GetParent(AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\')).FullName
                      : Path.GetFullPath(args[1]);
        if (!File.Exists(Path.Combine(Root,"fixture.flag"))) return 2;
        if (window) return PreviewGeneratorUpdate.RunWindow(args, Root, Receive);
        string config = Path.Combine(Root, @"PreviewGenerator.lrplugin\bin\updates\Release.json");
        var check = PreviewGeneratorUpdate.Run("check", "pl", null, config, Root, Receive);
        if (Equals(check["code"], "LR_UPDATE_CURRENT")) { Console.WriteLine("CURRENT"); return 0; }
        if (!Equals(check["code"], "LR_UPDATE_AUTO_AVAILABLE")) return 3;
        var started = PreviewGeneratorUpdate.OpenWindow(config, Root, "pl", (string)check["release"]);
        if (!Equals(started["code"], "LR_UPDATE_WINDOW_OPEN") || started.ContainsKey("output")) return 4;
        Console.WriteLine("OPEN");
        return 0;
    }
}

internal static class UpdateWindow
{
    internal static int Run(string language, Func<Action<string,long,long>, Func<bool>, string> operation, Action ready, string local, string knownPath, bool recovery)
    {
        string state = Path.Combine(TestAutomaticFlow.Root,"PreviewGeneratorUpdates");
        if (recovery || !String.Equals(knownPath, Path.Combine(TestAutomaticFlow.Root, "PreviewGenerator.lrplugin"),
            StringComparison.OrdinalIgnoreCase)) throw new Exception("Target not shown in window");
        string announced = null;
        var phases = new List<string>();
        var timer = Stopwatch.StartNew();
        bool bytes = false;
        try
        {
            ready();
            string result = operation((phase,done,total) => {
                if (phase.StartsWith("version:")) { announced = phase; return; }
                if (phases.Count == 0 || phases[phases.Count-1] != phase) phases.Add(phase);
                if (phase == "download" && done > 0 && done < total) bytes = true;
                if (phase == "waiting") {
                    File.WriteAllText(Path.Combine(state,"waiting"),"1");
                    while (File.Exists(Path.Combine(state,"open")) && timer.ElapsedMilliseconds < 30000)
                        Thread.Sleep(50);
                }
            }, () => timer.ElapsedMilliseconds > 30000);
            if (announced == null || !announced.EndsWith(">" + result)) throw new Exception("Missing version");
            if (!bytes || string.Join(",",phases) != "check,download,verify,extract,waiting,apply")
                throw new Exception("Unexpected phases " + string.Join(",",phases));
            File.WriteAllText(Path.Combine(state,"completed"),result);
            return 0;
        }
        catch (Exception problem) { File.WriteAllText(Path.Combine(state,"failed"),problem.Message); return 1; }
    }
}
