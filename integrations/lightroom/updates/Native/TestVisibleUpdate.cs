// No real profile, network, Lightroom or registry write.
using System;
using System.IO;
using System.Collections.Generic;

internal static class TestVisibleUpdate
{
    static void Check(bool ok) { if (!ok) throw new Exception("TestVisibleUpdate failed"); }

    public static int Main(string[] args)
    {
        string local = Path.GetFullPath(args[0]);
        string state = Directory.CreateDirectory(Path.Combine(local, "PreviewGeneratorUpdates")).FullName;
        var seen = new List<string>();
        bool stop = false;
        Action<string,long,long> report = (stage,a,b) => seen.Add(stage + ":" + a + "/" + b);
        using (var buffer = new PreviewGeneratorUpdate.ProgressBuffer("download", 99, report, () => stop))
        {
            buffer.Write(new byte[50],0,50);
            buffer.Write(new byte[40],0,40);
            Check(seen.Contains("download:50/99") && seen.Contains("download:90/99"));
            stop = true;
            try { buffer.Write(new byte[9],0,9); throw new Exception("cancel missed"); }
            catch (OperationCanceledException) { Check(buffer.Length == 90); }
        }
        try
        {
            PreviewGeneratorUpdate.VisibleOperation(local, "1.7.0", report, () => false,
                (notify,cancel) => {notify("check",0,0); throw new InvalidOperationException("LR_UPDATE_NETWORK");});
            throw new Exception("network failure ignored");
        }
        catch (InvalidOperationException failure)
        {
            Check(failure.Message == "LR_UPDATE_NETWORK" && failure.Data["id"] != null);
            var record = File.ReadAllText(Path.Combine(state, "update-events.jsonl"));
            Check(record.Contains((string)failure.Data["id"]) && record.Contains("LR_UPDATE_NETWORK") && !record.Contains(local));
        }
        string version = PreviewGeneratorUpdate.VisibleOperation(local,"1.7.0",report, () => false,
            (notify,cancel) => new Dictionary<string,object> {{"code","LR_UPDATE_CURRENT"}});
        Check(version == "current:1.7.0");
        try {
            PreviewGeneratorUpdate.VisibleOperation(local,"1.7.0",report, () => false,
                (notify,cancel) => new Dictionary<string,object> {{"code","LR_UPDATE_QUEUED"}});
            throw new Exception("queue mistaken for success");
        } catch (InvalidOperationException error) {Check(error.Message == "LR_UPDATE_APPLY_BUSY");}
        try {
            bool cancelled = false;
            PreviewGeneratorUpdate.VisibleOperation(local, "1.7.0", report, () => cancelled, (notify,stopRequested) => {
                cancelled = true;
                throw new InvalidOperationException("LR_UPDATE_NETWORK");
            });
            throw new Exception("network cancellation missed");
        } catch (OperationCanceledException) { }
        Check(PortableApply.RecoverOnly(state,report) == "nothing");
        string source = Path.Combine(local, "test-source");
        File.WriteAllText(source, "original");
        string target = Path.Combine(state, "fixture.exe");
        File.WriteAllText(target, "broken copy");
        PreviewGeneratorUpdate.CopyHost(source,target, "0682c5f2076f099c34cfdd15a9e063849ed437a49677e6fcc5b4198c76575be5");
        Check(File.ReadAllText(target) == "original");
        Console.WriteLine("PASS byte progress, cancellation, correlated diagnostic, current version, queue, recovery, repair");
        return 0;
    }
}
