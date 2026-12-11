# cam2lcd_200mini public engineering overlay

Public engineering overlay for an OV5640 camera-to-DDR3-to-7-inch-LCD
pipeline on the Pango PG2L200H / Pangu 200K-MINI board.

This repository intentionally contains only project-specific integration code,
tests, scripts and engineering notes. It does **not** redistribute vendor
bitstreams, encrypted IP or proprietary simulation models.

## Result

- Display timing: 1024x600 at about 60.8 Hz
- Camera capture: OV5640, 1280x720 input cropped to 1024 pixels per line
- Capture rate in the final dual-camera build: about 14-15 fps
- Framebuffer: dual-bank line-buffer engine backed by DDR3
- Board-proven variants: crop, horizontal 1x3 Gaussian experiment, P4
  auto-exposure with AGC ceiling, and KEY2 camera switching

The detailed root-cause and verification record is in
[`DELIVERY_REPORT.md`](DELIVERY_REPORT.md).

## What is included

- Project-specific top-level integration in `rtl/cam2lcd2_top.v`
- UART telemetry module in `rtl/cam_dbg.v`
- Experimental scaler and Gaussian RTL
- Testbenches and golden-model scripts
- PDS flow, timing, programming and flash helpers
- Delivery reports and design notes

## What is intentionally omitted

The working project depends on files supplied with the Pango development
environment or board vendor package:

- `ip/DDR_200H/` and its generated DDR PHY/controller wrappers
- `ip/afifo_*` and `ip/*fram_buf` generated memory/cache IP
- vendor camera tutorial RTL under `rtl/camera/` and `rtl/tutorial/`
- vendor HDMI helper RTL
- vendor PLL and UART helper RTL
- Micron DDR simulation models
- `.sbit` bitstreams and PDS build logs

Those files are proprietary and are not covered by this repository's license.
Obtain them from the board vendor and the licensed Pango PDS/install package
before attempting a full build.

## Integration

1. Create a private working tree from the vendor reference project.
2. Obtain Pango PDS 2025.2 and the authorized DDR_200H/IP package.
3. Overlay the files from this repository onto that working tree.
4. Regenerate IP if the local PDS version or license differs.
5. Run the three release gates before programming hardware:
   - constant-fold / dangling-network review
   - no dropped timing constraints
   - zero `device_map` errors and non-negative setup/hold slack

The Tcl scripts reference vendor paths such as `rtl/tutorial/`,
`rtl/camera/`, `rtl/pll_80m.v`, `rtl/uart_tx.v`, and `ip/`. Their presence in
a script is an integration requirement, not a redistribution of those files.

## Simulation

Some self-contained tests can run with Icarus Verilog once the private vendor
baseline is assembled:

```bash
cd scripts
iverilog -g2005 -o t.vvp tb_wr_buf.v ../rtl/tutorial/wr_buf.v stub_rambuf.v
vvp t.vvp

iverilog -g2005 -o t.vvp tb_gauss3x3.v ../rtl/video_gauss3x3.v
vvp t.vvp
```

Golden-model utilities:

```bash
python scripts/golden_scale.py
python scripts/golden_gauss.py
```

## Hardware note

The final working setup uses:

- LCD connector: J26
- Camera connector: J10 / CAM0
- UART telemetry: onboard CP2102, 115200-8N1
- VADJ: 3.3 V

Use short direct connectors rather than loose jumper wires; intermittent data
lines produced repeatable column and color corruption during bring-up.

## License

Original code and documentation included in this repository are licensed under
the MIT License. Third-party vendor IP, board documentation, generated
bitstreams and proprietary simulation models are excluded; see
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
