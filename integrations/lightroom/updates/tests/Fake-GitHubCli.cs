using System;
using System.Threading;

internal static class OfflineGitHubCli
{
    public static int Main(string[] args)
    {
        if (args.Length != 8 || args[0] != "release" || args[1] != "download" ||
            args[2] != "--repo" || args[3] != "github.com/olywas/lightroom-preview-generator" ||
            args[4] != "--pattern" || args[6] != "--output" || args[7] != "-" ||
            Environment.GetEnvironmentVariable("GH_TOKEN") != null ||
            Environment.GetEnvironmentVariable("GH_PROMPT_DISABLED") != "1")
        {
            return 2;
        }

        switch (args[5])
        {
            case "latest.p7m":
            case "PreviewGenerator-Setup-0.2.0-x64.exe":
                using (var output = Console.OpenStandardOutput())
                {
                    output.Write(new byte[] { 0x00, 0xFF, 0x8A }, 0, 3);
                }
                return 0;
            case "PreviewGenerator-Setup-0.3.0-x64.exe":
                Console.Error.WriteLine("Fixture diagnostic only");
                return 1;
            case "PreviewGenerator-Setup-0.4.0-x64.exe":
                Thread.Sleep(15000);
                return 0;
            default:
                return 2;
        }
    }
}
