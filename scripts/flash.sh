#!/bin/bash
# One-click JTAG flash (shell version).
# usage: scripts/flash.sh [optional/path/to/file.sbit]
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PDSBIN=/c/Pango/PDS_2025.2-ads/bin
SBIT="${1:-$ROOT/proj/prj_tasks/pnr_1/generate_bitstream/cam2lcd_top.sbit}"
SBIT_W=$(cygpath -m "$SBIT" 2>/dev/null || echo "$SBIT")
[ -f "$SBIT" ] || { echo "[ERROR] bitstream not found: $SBIT"; exit 1; }

taskkill //F //IM cdt_js.exe >/dev/null 2>&1 || true
"$PDSBIN/cdt_js.exe" > "$ROOT/logs/js_auto.log" 2>&1 &
sleep 3
PORT=$(grep -o "use port : [0-9]*" "$ROOT/logs/js_auto.log" | grep -o "[0-9]*")
[ -n "$PORT" ] || { echo "[ERROR] jtag server start failed"; exit 1; }
echo "[1/3] JTAG server port = $PORT"

cat > "$ROOT/logs/flash_auto.tcl" <<TCL
cfg_connect -ip 127.0.0.1 -port $PORT
cfg_scan_chain
cfg_assign_file -file "$SBIT_W"
cfg_program
TCL
echo "[2/3] flashing: $SBIT"
"$PDSBIN/cdt_cfg_shell.exe" -file "$ROOT/logs/flash_auto.tcl" | tail -4
echo "[3/3] done - check 'The done bit is 1' above."
