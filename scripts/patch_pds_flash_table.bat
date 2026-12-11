@echo off
rem Add XTX XT25BF128 (0x0B4018) to PDS 2025.2 flash table.
rem Idempotent: does nothing if the entry already exists.
rem Backup: flash_list_cd.cfl.orig_bak next to the original file.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0patch_pds_flash_table.ps1"
exit /b %errorlevel%
