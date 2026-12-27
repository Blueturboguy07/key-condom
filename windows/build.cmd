@echo off
rem Build claw.exe, the Windows helper of Key Condom, into the folder of keycondom.py.
rem The C# compiler of the .NET Framework 4 is on each Windows 10 and 11: nothing to install.
rem "build.cmd test" also builds windows\testform.exe, the test window of the CI.
setlocal
set "FW=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319"
if not exist "%FW%\csc.exe" set "FW=%WINDIR%\Microsoft.NET\Framework\v4.0.30319"
if not exist "%FW%\csc.exe" (
  echo The C# compiler of the .NET Framework 4 is not on this computer.
  exit /b 1
)
for /f "usebackq" %%v in ("%~dp0..\VERSION") do set "V=%%v"
> "%~dp0version.cs" echo [assembly: System.Reflection.AssemblyVersion("%V%")]
"%FW%\csc.exe" /nologo /target:winexe /optimize+ /lib:"%FW%\WPF" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:UIAutomationClient.dll /r:UIAutomationTypes.dll /r:WindowsBase.dll /r:System.Web.Extensions.dll /r:System.Security.dll /out:"%~dp0..\claw.exe" "%~dp0claw.cs" "%~dp0report.cs" "%~dp0version.cs"
if errorlevel 1 exit /b 1
if /i "%~1"=="test" (
  "%FW%\csc.exe" /nologo /target:winexe /optimize+ /r:System.Windows.Forms.dll /r:System.Drawing.dll /out:"%~dp0testform.exe" "%~dp0testform.cs"
  if errorlevel 1 exit /b 1
)
echo Built claw.exe
