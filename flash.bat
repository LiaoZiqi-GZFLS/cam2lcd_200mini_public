@echo off
rem ============================================
rem  One-click JTAG flash (Pango boards)
rem  Usage : flash.bat [optional\path\to\file.sbit]
rem  Default: proj2 (v2 tutorial-family), else proj (v1)
rem ============================================
setlocal enabledelayedexpansion
set ROOT=D:\code\PDS\cam2lcd_200mini
set PDSBIN=C:\Pango\PDS_2025.2-ads\bin

set SBIT=%~1
if "%SBIT%"=="" (
  if exist "%ROOT%\proj2\prj_tasks\pnr_1\generate_bitstream\cam2lcd2_top.sbit" (
    set SBIT=%ROOT%\proj2\prj_tasks\pnr_1\generate_bitstream\cam2lcd2_top.sbit
  ) else (
    set SBIT=%ROOT%\proj\prj_tasks\pnr_1\generate_bitstream\cam2lcd_top.sbit
  )
)
if not exist "%SBIT%" (
  echo [ERROR] bitstream not found: %SBIT%
  goto :fail
)
set SBIT=%SBIT:\=/%

rem --- (re)start JTAG server ---
rem Fixed port 51234: cdt_js -port 0 can randomly land in a Windows reserved
rem range (Socket bind error); 51234 is outside the excluded ranges.
taskkill /F /IM cdt_js.exe >/dev/null 2>&1
ping -n 2 127.0.0.1 >nul 2>&1
type nul > "%ROOT%\logs\js_auto.log"
start "" /b cmd /c ""%PDSBIN%\cdt_js.exe" -port 51234 > "%ROOT%\logs\js_auto.log" 2>&1"

rem --- poll up to 12s for the self-reported port ---
set PORT=
for /l %%i in (1,1,12) do (
  if not defined PORT (
    for /f "tokens=9" %%a in ('findstr /c:"use port" "%ROOT%\logs\js_auto.log" 2^>nul') do set PORT=%%a
    if not defined PORT timeout /t 1 /nobreak >/dev/null
  )
)
if not defined PORT (
  echo [ERROR] JTAG server did not report a port, see logs\js_auto.log
  goto :fail
)
echo [1/3] JTAG server port = %PORT%

rem --- generate tcl and flash ---
> "%ROOT%\logs\flash_auto.tcl" (
  echo cfg_connect -ip 127.0.0.1 -port %PORT%
  echo cfg_scan_chain
  echo cfg_assign_file -file "%SBIT%"
  echo cfg_program
)
echo [2/3] flashing: %SBIT%
"%PDSBIN%\cdt_cfg_shell.exe" -file "%ROOT%\logs\flash_auto.tcl"
echo [3/3] finished - verify "The done bit is 1" above.
goto :eof
:fail
echo FLASH FAILED
exit /b 1
