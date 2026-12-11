// WiFyHot.exe — запускатель WiFyHot.ps1.
// Разработчик: Дилшод Имамалиев, Ташкентский государственный транспортный университет
// E-mail: dilimshod@gmail.com
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            string dir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WiFyHot");
            Directory.CreateDirectory(dir);
            string script = Extract("WiFyHot.ps1", dir);
            Extract("WiFyHot.ico", dir);

            // 64-битный powershell.exe (процесс AnyCPU без Prefer32Bit — без перенаправления WOW64)
            string powershell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(powershell)) throw new FileNotFoundException("Windows PowerShell 5.1 not found", powershell);

            bool cli = args.Length > 0;   // параметры (-Start, -Stop, -Status ...) — режим командной строки
            var sb = new StringBuilder("-NoProfile -STA -ExecutionPolicy Bypass ");
            if (!cli) sb.Append("-WindowStyle Hidden ");
            sb.Append("-File ").Append(Quote(script));
            foreach (string a in args) sb.Append(' ').Append(Quote(a));

            var psi = new ProcessStartInfo(powershell, sb.ToString())
            {
                UseShellExecute = false,
                CreateNoWindow = !cli,
                WorkingDirectory = dir,
            };
            psi.EnvironmentVariables["WIFYHOT_EXE"] = Application.ExecutablePath;

            using (Process p = Process.Start(psi))
            {
                if (!cli) return 0;
                p.WaitForExit();
                return p.ExitCode;
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "WiFyHot", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    // Распаковать встроенный ресурс; файл переписывается только если он изменился.
    private static string Extract(string name, string dir)
    {
        string path = Path.Combine(dir, name);
        byte[] data;
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        using (var ms = new MemoryStream())
        {
            if (s == null) throw new InvalidOperationException("Missing resource " + name);
            s.CopyTo(ms);
            data = ms.ToArray();
        }
        if (!File.Exists(path) || !Same(File.ReadAllBytes(path), data)) File.WriteAllBytes(path, data);
        return path;
    }

    private static bool Same(byte[] a, byte[] b)
    {
        if (a.Length != b.Length) return false;
        for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
        return true;
    }

    private static string Quote(string s)
    {
        if (s.Length > 0 && s.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return s;
        return "\"" + s.Replace("\"", "\\\"") + "\"";
    }
}
