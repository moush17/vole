# Runs clipboard_test.exs on Windows with a clipboard of its own. The clipboard belongs to the window station, so this script makes a private station and starts "mix test" in it.
# It never reads or writes the clipboard of a person: it ends with 3 when the new station is WinSta0, and clipboard_test.exs looks at the name again before its first test.
#   powershell -ExecutionPolicy Bypass -File test\clipboard.ps1 [-Seconds 180]
param([int]$Seconds = 180)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
if (-not (Get-Command mix.bat -ErrorAction SilentlyContinue)) { $env:PATH = "$env:ProgramFiles\Elixir\bin;$env:ProgramFiles\Erlang OTP\bin;$env:PATH" }
if (-not (Get-Command mix.bat -ErrorAction SilentlyContinue)) { throw 'there is no mix.bat on the PATH' }

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
public static class Station {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct Startup {
        public int cb; public string reserved, desktop, title;
        public int x, y, w, h, columns, rows, fill, flags; public short show, more; public IntPtr bytes, input, output, error;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct Made { public IntPtr process, thread; public int id, threadId; }
    [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateWindowStationW(string name, int flags, uint access, IntPtr security);
    [DllImport("user32", SetLastError = true)] static extern IntPtr GetProcessWindowStation();
    [DllImport("user32", SetLastError = true)] static extern bool SetProcessWindowStation(IntPtr station);
    [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr mode, int flags, uint access, IntPtr security);
    [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool GetUserObjectInformationW(IntPtr it, int what, StringBuilder to, int size, out int needed);
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcessW(string program, StringBuilder line, IntPtr a, IntPtr b, bool inherit, uint flags, IntPtr environment, string folder, ref Startup startup, out Made made);
    [DllImport("kernel32")] static extern bool CloseHandle(IntPtr it);
    const uint All = 0x10000000; // GENERIC_ALL
    static T Good<T>(T it, bool good) { if (!good) throw new Win32Exception(); return it; }

    /// Makes the station with one desktop and returns its name. Both live until this process ends.
    public static string Make() {
        // Only an administrator may give a name. For others, Windows takes one from the login, and that station can be there already.
        IntPtr station = CreateWindowStationW("vole-" + System.Diagnostics.Process.GetCurrentProcess().Id, 0, All, IntPtr.Zero);
        if (station == IntPtr.Zero) station = CreateWindowStationW(null, 0, All, IntPtr.Zero);
        Good(0, station != IntPtr.Zero);
        var name = new StringBuilder(256);
        int needed;
        Good(0, GetUserObjectInformationW(station, 2, name, 512, out needed));
        if (name.Length == 0 || string.Equals(name.ToString(), "WinSta0", StringComparison.OrdinalIgnoreCase)) return "WinSta0";
        IntPtr old = GetProcessWindowStation();
        Good(0, SetProcessWindowStation(station));
        try {
            IntPtr desktop = CreateDesktopW("vole", IntPtr.Zero, IntPtr.Zero, 0, All, IntPtr.Zero);
            Good(0, desktop != IntPtr.Zero);
        } finally { SetProcessWindowStation(old); }
        return name.ToString();
    }

    /// JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    [StructLayout(LayoutKind.Sequential)]
    public struct Limits {
        public long time, jobTime; public uint flags; public UIntPtr least, most; public uint count; public UIntPtr processors; public uint priority, order;
        public ulong a, b, c, d, e, f; public UIntPtr memory, jobMemory, peak, jobPeak;
    }
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateJobObjectW(IntPtr security, string name);
    [DllImport("kernel32", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr job, int what, ref Limits limits, int size);
    [DllImport("kernel32", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32", SetLastError = true)] static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32")] static extern bool TerminateProcess(IntPtr process, uint code);
    static IntPtr job;

    /// Ends the program and all that it started. Windows does the same when this process ends, also after Ctrl+C or an error, because only this process has the job.
    public static void End() {
        if (job != IntPtr.Zero) CloseHandle(job);
        job = IntPtr.Zero;
    }
    /// Starts a program there, in a job.
    public static void Start(string station, string line, string folder) {
        job = CreateJobObjectW(IntPtr.Zero, null);
        Good(0, job != IntPtr.Zero);
        // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE, and 9 is JobObjectExtendedLimitInformation.
        var limits = new Limits { flags = 0x2000 };
        Good(0, SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf(typeof(Limits))));
        var s = new Startup { desktop = station + "\\vole" };
        s.cb = Marshal.SizeOf(typeof(Startup));
        Made made;
        // CREATE_NO_WINDOW and CREATE_SUSPENDED: it starts nothing before it is in the job.
        Good(0, CreateProcessW(null, new StringBuilder(line), IntPtr.Zero, IntPtr.Zero, false, 0x08000004, IntPtr.Zero, folder, ref s, out made));
        try {
            Good(0, AssignProcessToJobObject(job, made.process));
            Good(0, ResumeThread(made.thread) != 0xFFFFFFFF);
        } catch {
            TerminateProcess(made.process, 1);
            throw;
        } finally {
            CloseHandle(made.thread);
            CloseHandle(made.process);
        }
    }
}
'@

$station = [Station]::Make()
"the station is $station"
if ($station -eq 'WinSta0') { 'refused: this is the clipboard of a person'; exit 3 }
$out = Join-Path ([IO.Path]::GetTempPath()) "vole-clipboard-$PID"
New-Item -ItemType Directory $out | Out-Null
$env:VOLE_STATION = '1'
$code = 1
try {
  # The exit code goes into a file. It counts only when a number is in it: the file is there before the number.
  Set-Content -Encoding ascii "$out\run.cmd" '@echo off', 'call mix.bat test test/clipboard_test.exs > "%~dp0out.txt" 2>&1 < nul', '> "%~dp0code.txt" echo %errorlevel%'
  [Station]::Start($station, "cmd.exe /d /c `"$out\run.cmd`"", $root)
  $end = (Get-Date).AddSeconds($Seconds)
  do {
    Start-Sleep -Milliseconds 200
    $text = "$(Get-Content "$out\code.txt" -ErrorAction SilentlyContinue)".Trim()
  } until ($text -match '^-?\d+$' -or (Get-Date) -ge $end)
  if ($text -match '^-?\d+$') { $code = [int]$text } else { "no exit code after $Seconds s" }
  [Station]::End()
  if (Test-Path "$out\out.txt") { Get-Content -Encoding UTF8 "$out\out.txt" }
} finally {
  [Station]::End()
  $env:VOLE_STATION = $null
  # The files are free a moment after the end of the programs.
  Start-Sleep -Milliseconds 300
  Remove-Item -Recurse -Force $out -ErrorAction SilentlyContinue
}
"exit $code"
exit $code
