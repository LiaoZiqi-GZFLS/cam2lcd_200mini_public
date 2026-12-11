@echo off
rem ============================================================
rem  cam2lcd_200mini : program bitstream into SPI flash (JTAG indirect)
rem  Board : Pangu 676 200K MINI (PG2L200H) + XTX XT25BF128
rem
rem  Usage:
rem    flash_spi.bat                  flash deliver_fix31/cam2lcd2_top.sbit
rem    flash_spi.bat path\to\x.sbit   flash the given sbit
rem    flash_spi.bat --scan           create sfc + scan only (no write)
rem
rem  Prereq: PDS 2025.2, Pango USB Cable II, board powered
rem  Note  : PDS flash table must contain XT25BF128
rem          run scripts\patch_pds_flash_table.bat once after PDS reinstall
rem ============================================================
setlocal
set ROOT=%~dp0
set PDSBIN=C:\Pango\PDS_2025.2-ads\bin
set CFL=C:\Pango\PDS_2025.2-ads\arch\vendor\pango\arch\cdt\flash_list_cd.cfl
set FOUT=%ROOT%flash_out
set PORT=51234
set CABLE_FREQ=1MHz

set SBIT=%~1
set DRYRUN=
if /i "%SBIT%"=="--scan" (
  set DRYRUN=1
  set SBIT=
)
if "%SBIT%"=="" set SBIT=%ROOT%deliver_fix31\cam2lcd2_top.sbit
if not exist "%SBIT%" (
  echo [ERROR] bitstream not found: %SBIT%
  goto :fail
)
set SBIT_T=%SBIT:\=/%
set SFC=%FOUT%\cam2lcd2_spi_flash.sfc
set SFC_T=%SFC:\=/%
set RB=%FOUT%\readback\cam2lcd2_spi_flash_rb.sfc
set RB_T=%RB:\=/%

findstr /c:"XT25BF128" "%CFL%" >nul 2>&1
if errorlevel 1 (
  echo [ERROR] PDS flash table has no XT25BF128 entry:
  echo         %CFL%
  echo         Run scripts\patch_pds_flash_table.bat first.
  goto :fail
)

if not exist "%FOUT%" mkdir "%FOUT%"
if not exist "%FOUT%\readback" mkdir "%FOUT%\readback"

rem ---------- 1/5 sbit -> sfc ----------
> "%FOUT%\gen_sfc.tcl" echo cfg_gen_sfc -sbit %SBIT_T% -sfc %SFC_T% -device_name XT25BF128 -sbit_start_address 0
"%PDSBIN%\cdt_cfg_shell.exe" -file "%FOUT%\gen_sfc.tcl" > "%FOUT%\gen_sfc.log" 2>&1
if errorlevel 1 goto :fail
if not exist "%SFC%" goto :fail
for %%A in ("%SFC%") do if %%~zA LSS 1000000 (
  echo [ERROR] sfc looks invalid: %%~zA bytes
  goto :fail
)
echo [1/5] sfc ok: %SFC%

rem ---------- 2/5 jtag server ----------
taskkill /F /IM cdt_js.exe >nul 2>&1
ping -n 2 127.0.0.1 >nul
type nul > "%FOUT%\js.log"
start "" /b cmd /c ""%PDSBIN%\cdt_js.exe" -port %PORT% > "%FOUT%\js.log" 2>&1"
set READY=
for /l %%i in (1,1,12) do (
  if not defined READY (
    findstr /c:"use port" "%FOUT%\js.log" >nul 2>&1
    if not errorlevel 1 set READY=1
    if not defined READY ping -n 2 127.0.0.1 >nul
  )
)
if not defined READY (
  echo [ERROR] JTAG server did not start, see flash_out\js.log
  goto :fail
)
echo [2/5] JTAG server port %PORT%

rem ---------- 3/5 scan / erase / program / verify ----------
> "%FOUT%\program.tcl" (
  echo cfg_connect -ip 127.0.0.1 -port %PORT%
  echo cfg_set_cable_property -index 0 -freq %CABLE_FREQ%
  echo cfg_scan_chain
  echo cfg_jtag_flash_scan_device -device_index 0
)
if defined DRYRUN goto :program_ready
>> "%FOUT%\program.tcl" (
  echo cfg_jtag_flash_assign_file -file %SFC_T% -device_index 0
  echo cfg_jtag_flash_erase -device_index 0
  echo cfg_jtag_flash_program -device_index 0
  echo cfg_jtag_flash_verify -device_index 0
)
:program_ready
>> "%FOUT%\program.tcl" echo cfg_disconnect

"%PDSBIN%\cdt_cfg_shell.exe" -file "%FOUT%\program.tcl" > "%FOUT%\program.log" 2>&1
type "%FOUT%\program.log"
findstr /i /c:"failed" /c:"E: " "%FOUT%\program.log" >nul 2>&1
if not errorlevel 1 (
  echo [ERROR] program step reported errors, see flash_out\program.log
  goto :fail
)
if defined DRYRUN (
  echo [3/5] scan ok - dry run, nothing written
  goto :done
)
echo [3/5] erase/program/verify done

rem ---------- 4/5 readback ----------
> "%FOUT%\readback.tcl" (
  echo cfg_connect -ip 127.0.0.1 -port %PORT%
  echo cfg_set_cable_property -index 0 -freq %CABLE_FREQ%
  echo cfg_scan_chain
  echo cfg_jtag_flash_scan_device -device_index 0
  echo cfg_jtag_flash_assign_file -file %SFC_T% -device_index 0
  echo cfg_jtag_flash_readback -file %RB_T% -device_index 0
  echo cfg_disconnect
)
"%PDSBIN%\cdt_cfg_shell.exe" -file "%FOUT%\readback.tcl" > "%FOUT%\readback.log" 2>&1
if not exist "%RB%" (
  echo [ERROR] readback file missing, see flash_out\readback.log
  goto :fail
)

rem ---------- 5/5 compare ----------
fc /b "%SFC%" "%RB%" > "%FOUT%\readback.diff" 2>&1
if errorlevel 1 (
  echo [ERROR] readback MISMATCH, see flash_out\readback.diff
  goto :fail
)
echo [5/5] readback MATCH - power cycle the board to boot from flash.
goto :done

:done
echo DONE
exit /b 0

:fail
echo FLASH SPI FAILED
exit /b 1
