using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;

[assembly: AssemblyTitle("Defender Remover - Execution Policy Fix")]
[assembly: AssemblyDescription("Launcher variant that fixes the upstream Defender Remover .exe silently exiting when the PowerShell execution policy is Restricted, plus a completion tool for partial removals")]
[assembly: AssemblyProduct("defender-remover-execpolicy-fix")]
[assembly: AssemblyCompany("defender-remover-execpolicy-fix contributors")]
[assembly: AssemblyCopyright("MIT")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

namespace DefenderRemoverFix
{
    /// <summary>
    /// What this does (作用):
    ///   Single entry point that wraps the two PowerShell scripts in this
    ///   repository:
    ///
    ///     Run-DefenderRemover.ps1     fixes the launch path of the upstream
    ///                                 Defender.Remover.exe, which exits instantly
    ///                                 when the execution policy is Restricted
    ///     Finish-DefenderRemoval.ps1  completes a partial removal (the loaded
    ///                                 WdFilter driver refuses deletion of its own
    ///                                 service keys, so it has to be disabled and
    ///                                 a reboot done before deleting)
    ///
    ///   Both scripts are embedded as resources and started with an explicit
    ///   -ExecutionPolicy Bypass, which is the one thing the upstream packaged
    ///   .exe does not do. Because the policy applies to the child process only,
    ///   this works even on a machine whose policy is Restricted, and nothing is
    ///   changed system-wide.
    ///
    ///   With no arguments an interactive menu is shown; with -Mode it can be
    ///   driven from a script.
    /// </summary>
    internal static class Program
    {
        private const string ScriptRun = "Run-DefenderRemover.ps1";
        private const string ScriptFinish = "Finish-DefenderRemoval.ps1";
        private const string Banner = "Defender Remover - Execution Policy Fix";

        [STAThread]
        private static int Main(string[] args)
        {
            try { Console.OutputEncoding = Encoding.UTF8; } catch { }

            Console.WriteLine();
            Console.WriteLine(Banner);
            Console.WriteLine(new string('=', Banner.Length));
            Console.WriteLine();
            Console.WriteLine("  variant launcher for github.com/ionuttbara/windows-defender-remover");
            Console.WriteLine();

            string mode = "menu";
            List<string> passthrough = new List<string>();
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (string.Equals(a, "-Mode", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(a, "--mode", StringComparison.OrdinalIgnoreCase))
                {
                    if (i + 1 < args.Length) { mode = args[++i]; }
                }
                else if (a.StartsWith("-Mode=", StringComparison.OrdinalIgnoreCase))
                {
                    mode = a.Substring(6);
                }
                else
                {
                    passthrough.Add(a);
                }
            }

            if (string.Equals(mode, "menu", StringComparison.OrdinalIgnoreCase) ||
                string.IsNullOrWhiteSpace(mode))
            {
                mode = AskMenu();
            }

            if (string.Equals(mode, "exit", StringComparison.OrdinalIgnoreCase))
            {
                return 0;
            }

            string script;
            List<string> psArgs = new List<string>();

            switch (mode.ToLowerInvariant())
            {
                case "diagnose":
                    script = ScriptRun; psArgs.Add("-Mode"); psArgs.Add("Diagnose");
                    break;
                case "detect":
                    script = ScriptRun; psArgs.Add("-Mode"); psArgs.Add("Detect");
                    break;
                case "fix":
                case "run":
                case "auto":
                    script = ScriptRun; psArgs.Add("-Mode"); psArgs.Add("Auto");
                    break;
                case "payload":
                    script = ScriptRun; psArgs.Add("-Mode"); psArgs.Add("Payload");
                    break;
                case "restore":
                    script = ScriptRun; psArgs.Add("-Mode"); psArgs.Add("Restore");
                    break;
                case "finish":
                    script = ScriptFinish; psArgs.Add("-Phase"); psArgs.Add("Auto");
                    break;
                case "prepare":
                    script = ScriptFinish; psArgs.Add("-Phase"); psArgs.Add("Prepare");
                    break;
                case "remove":
                    script = ScriptFinish; psArgs.Add("-Phase"); psArgs.Add("Remove");
                    break;
                case "verify":
                    script = ScriptFinish; psArgs.Add("-Phase"); psArgs.Add("Verify"); psArgs.Add("-NoPause");
                    break;
                default:
                    Console.Error.WriteLine("[FAIL] unknown mode '" + mode + "'");
                    Console.Error.WriteLine("       valid: diagnose detect fix payload restore finish prepare remove verify");
                    Pause();
                    return 2;
            }

            psArgs.AddRange(passthrough);
            return RunScript(script, psArgs, args.Length == 0);
        }

        private static string AskMenu()
        {
            while (true)
            {
                Console.WriteLine("  What do you want to do?");
                Console.WriteLine();
                Console.WriteLine("    [1] Diagnose   check whether the policy blocks the upstream tool");
                Console.WriteLine("    [2] Fix & Run  start the upstream Defender Remover with the workaround");
                Console.WriteLine("    [3] Finish     complete a partial removal (disable, reboot, delete)");
                Console.WriteLine("    [4] Verify     read-only check of what is still installed");
                Console.WriteLine("    [0] Exit");
                Console.WriteLine();
                Console.Write("  choice: ");

                string answer = Console.ReadLine();
                if (answer == null) { return "exit"; }

                switch (answer.Trim())
                {
                    case "1": return "diagnose";
                    case "2": return "fix";
                    case "3": return "finish";
                    case "4": return "verify";
                    case "0": return "exit";
                    case "":
                        break;
                    default:
                        Console.WriteLine();
                        Console.WriteLine("  not a valid choice");
                        Console.WriteLine();
                        break;
                }
            }
        }

        private static int RunScript(string scriptName, List<string> psArgs, bool interactive)
        {
            string workDir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "DefenderRemoverFix");

            string scriptPath;
            try
            {
                Directory.CreateDirectory(workDir);
                scriptPath = Path.Combine(workDir, scriptName);
                WriteResource(scriptPath, scriptName);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("[FAIL] cannot unpack the script: " + ex.Message);
                if (interactive) { Pause(); }
                return 1;
            }

            string powershell = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.System),
                @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(powershell))
            {
                powershell = "powershell.exe";
            }

            StringBuilder arguments = new StringBuilder();
            arguments.Append("-NoProfile -ExecutionPolicy Bypass -File ").Append(Quote(scriptPath));
            foreach (string argument in psArgs)
            {
                arguments.Append(' ').Append(Quote(argument));
            }

            ProcessStartInfo psi = new ProcessStartInfo(powershell);
            psi.UseShellExecute = false;
            psi.WorkingDirectory = workDir;
            psi.Arguments = arguments.ToString();

            try
            {
                using (Process child = Process.Start(psi))
                {
                    if (child == null)
                    {
                        Console.Error.WriteLine("[FAIL] could not start powershell.exe");
                        if (interactive) { Pause(); }
                        return 1;
                    }

                    child.WaitForExit();
                    int code = child.ExitCode;

                    if (interactive)
                    {
                        Console.WriteLine();
                        if (code != 0)
                        {
                            Console.WriteLine("[exit code " + code + "] logs: " + Path.Combine(workDir, "logs"));
                        }
                        Pause();
                    }

                    return code;
                }
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("[FAIL] " + ex.Message);
                if (interactive) { Pause(); }
                return 1;
            }
        }

        private static string Quote(string value)
        {
            if (string.IsNullOrEmpty(value))
            {
                return "\"\"";
            }
            if (value.IndexOfAny(new char[] { ' ', '\t', '"' }) < 0)
            {
                return value;
            }
            return "\"" + value.Replace("\"", "\\\"") + "\"";
        }

        private static void WriteResource(string path, string resourceName)
        {
            Assembly assembly = Assembly.GetExecutingAssembly();
            using (Stream source = assembly.GetManifestResourceStream(resourceName))
            {
                if (source == null)
                {
                    throw new InvalidOperationException(
                        "embedded resource '" + resourceName + "' is missing from the build");
                }

                using (FileStream target = new FileStream(
                    path, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    source.CopyTo(target);
                }
            }
        }

        private static void Pause()
        {
            try
            {
                Console.WriteLine();
                Console.WriteLine("Press any key to close this window...");
                Console.ReadKey(true);
            }
            catch { }
        }
    }
}
