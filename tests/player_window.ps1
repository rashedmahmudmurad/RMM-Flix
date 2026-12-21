$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('rmm-window-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($scratch) | Out-Null
$stub = @'
namespace RMMFlix {
static class BuiltinTmdb { public static bool Available { get { return false; } } public static string ReadToken { get { return ""; } } public static string ApiKey { get { return ""; } } }
static class WindowSmoke {
 [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool SetProcessDPIAware();
 public static int Main(string[] args) {
  SetProcessDPIAware();
  Paths.Data=args[0]; string mpv=args[1]; string file=System.IO.Path.Combine(Paths.Data,"player-window.json");
  for(int pass=0;pass<2;pass++) {
   var p=System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(mpv,"--no-config --idle=yes --force-window=yes --ao=null --geometry="+(pass==0?"960x640+120+90":"800x500+400+200")) { UseShellExecute=false,CreateNoWindow=true });
   try { System.Threading.Thread.Sleep(800);var window=new PlayerWindow(); for(int i=0;i<10;i++) { System.Threading.Thread.Sleep(250);window.Poll(p); } }
   finally { if(!p.HasExited) {p.Kill();p.WaitForExit();} }
   if(!System.IO.File.Exists(file)) throw new System.Exception("Bounds were not saved");
   string value=System.IO.File.ReadAllText(file);
   if(pass==0) System.IO.File.WriteAllText(file+".expected",value);
   else if(value!=System.IO.File.ReadAllText(file+".expected")) throw new System.Exception("Window bounds were not restored: "+value);
  }
  System.Console.WriteLine("PASS C# 5 launcher: actual mpv window position and size saved/restored across restart");return 0;
 }
}}
'@
[IO.File]::WriteAllText((Join-Path $scratch 'Smoke.cs'), $stub)
$csc = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
$exe = Join-Path $scratch 'WindowSmoke.exe'
& $csc /nologo /langversion:5 /target:exe /main:RMMFlix.WindowSmoke /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll "/out:$exe" (Join-Path $root 'packaging/launcher/RMMFlixLauncher.cs') (Join-Path $root 'packaging/out/work/BuildInfo.cs') (Join-Path $scratch 'Smoke.cs')
if ($LASTEXITCODE -ne 0) { throw 'C# 5 compile failed' }
& $exe $scratch (Join-Path $root 'packaging/out/bootstrap-check/mpv-20261210-afd386480c/mpv.exe')
if ($LASTEXITCODE -ne 0) { throw 'Window bounds smoke failed' }
