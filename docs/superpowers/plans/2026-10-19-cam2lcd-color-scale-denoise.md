# cam2lcd 色彩/缩放/降噪 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 cam2lcd2 通路上完成 OV5640 曝光/白平衡 A/B 调优、5:4 双线性缩放（1280×720→1024×576，上下 12 行黑边）和 3×3 高斯降噪（KEY1 可开关），并保持现有 DDR/显示/遥测体系不变。

**Architecture:** 相机 SCCB 表按 `SENSOR_PROFILE` 编译期档位做 A/B；采集后插入新 `video_scale_bilinear`，写侧改为 576 行、framebuf `V_NUM=576`，读窗口居中；显示域在 RGB565→888（位复制）后插入 `video_gauss3x3`，读窗口提前 1 行预取、面板 DE 后移 1 行，保持 12/12 黑边。

**Tech Stack:** Verilog-2005、Pango PDS 2025.2-ads、iverilog（Git Bash）、Python 3（golden 模型）、OV5640 SCCB、UART 遥测（COM7, 115200）。

---

## 0. 前置条件与纪律

- 设计依据：`docs/superpowers/specs/2026-10-19-cam2lcd-color-scale-denoise-design.md`（提交 `b790ac7` + `30e7f6a`）。
- **烧板必须得到用户明确同意**；本文中所有 `flash.bat` 步骤都先确认板子空闲。
- 工作区已有未提交的 `flash.bat` JTAG 端口修复；不要把它混进功能提交（Task 15 单独提交）。
- Git 提交使用一次性环境变量（本机无 git 身份，绝不改 config）：
  ```bash
  GIT_AUTHOR_NAME="LiaoZiqi-GZFLS" GIT_AUTHOR_EMAIL="108562065+LiaoZiqi-GZFLS@users.noreply.github.com" \
  GIT_COMMITTER_NAME="LiaoZiqi-GZFLS" GIT_COMMITTER_EMAIL="108562065+LiaoZiqi-GZFLS@users.noreply.github.com" \
  git commit -m "<message>" -- <files>
  ```
- 构建命令（约 6 分钟；会先删 `proj2`，失败会销毁上一份 sbit，先备份）：
  ```bash
  /c/Pango/PDS_2025.2-ads/bin/pds_shell.exe -file scripts/run_flow2.tcl > run_<tag>.log 2>&1
  tail -1 run_<tag>.log     # 期望: === CAM2LCD2 FLOW DONE ===
  ```
- 烧板前三闸门：
  ```bash
  grep -nE "stuck at constant|dangling" run_<tag>.log          # 只允许既有白名单
  grep -nE "STA-3009|SDC-2030" run_<tag>.log                   # 必须为空
  grep -nE "dev_map.*successfully" run_<tag>.log               # 0 error
  ```
- 仿真（Git Bash，iverilog）：
  ```bash
  cd scripts
  iverilog -g2005 -o t.vvp <tb>.v <dut>.v && vvp t.vvp
  ```
- 遥测采集（ASCII-only，避免 Windows GBK 崩溃）：
  ```bash
  python -u -c "import serial,time; s=serial.Serial('COM7',115200,timeout=1); t=time.time();\nwhile time.time()-t<10: print(s.readline().decode('ascii','replace'),end='')"
  ```
- 资源基线（fix31）：LUT 4,891/120,300（5%）、CLMA 1,918/30,075（7%）、DRAM 11/415（3%）、APM 0。

## 1. 文件结构

| 文件 | 责任 |
|---|---|
| `rtl/video_scale_bilinear.v` | 新增：5:4 双线性缩放、1024×576 行包络 |
| `rtl/video_gauss3x3.v` | 新增：3×3 高斯、可旁路、1 行延迟 |
| `rtl/cam2lcd2_top.v` | 集成缩放/降噪、去裁切、V_NUM/读窗口、565→888、KEY1/LED1 |
| `rtl/camera/data_init.v` | `SENSOR_PROFILE` A/B 档位与最终寄存器 |
| `constraints/cam2lcd2.fdc` | KEY1/LED1 引脚 |
| `rtl/cam_dbg.v` | 遥测口径注释（A/F、R/V、S） |
| `scripts/run_flow2.tcl` | `add_design` 两个新模块 |
| `scripts/golden_scale.py`、`scripts/golden_gauss.py` | Python 黄金模型 |
| `scripts/tb_scale_bilinear.v`、`scripts/tb_gauss3x3.v`、`scripts/tb_scale_chain.v` | 仿真装置 |
| `scripts/tb_data_init_profile.v` | SCCB 档位白盒单测 |
| `DELIVERY_REPORT.md` | 最终判据/指纹/遥测口径 |

---

## Phase 1：Sensor 曝光/白平衡 A/B

### Task 1：记录基线

**Files:** 无代码改动；日志写到 `logs/`。

- [ ] **Step 1：确认当前交付指纹**

Run:
```bash
cd /d/code/PDS/cam2lcd_200mini
md5sum proj2/prj_tasks/pnr_1/generate_bitstream/cam2lcd2_top.sbit
```
Expected: `de2cb43d31c995c65c4e57d95526b078`（fix31）。

- [ ] **Step 2：采集基线遥测（板子空闲、相机直插）**

Run:
```bash
python -u -c "import serial,time; s=serial.Serial('COM7',115200,timeout=1); t=time.time();\nwhile time.time()-t<10: print(s.readline().decode('ascii','replace'),end='')" > logs/baseline_uart.log
grep -c "^I=" logs/baseline_uart.log
```
Expected: 有若干 `I=1 ... S=0 ...` 行；记录 `A/F`、`R/V`、`V/F`、`pL`。

- [ ] **Step 3：拍基线样张**

用同一物体、同一位置分别拍：正常光、强光直射、暗处。保存到 `docs/bringup/2026-10-19-baseline/`（用户拍照，记录文件名）。记录强光色块大小/颜色、暗场偏色。

---

### Task 2：`SENSOR_PROFILE` 档位 + 白盒单测

**Files:**
- Modify: `rtl/camera/data_init.v`
- Test: `scripts/tb_data_init_profile.v`

- [ ] **Step 1：先写失败的白盒单测**

Create `scripts/tb_data_init_profile.v`:
```verilog
`timescale 1ns/1ps
module tb_data_init_profile;
    parameter PROFILE = 0;
    reg sys_clk = 0, sys_rst_n = 0, cfg_end = 0;
    wire cfg_start, cfg_done;
    wire [23:0] cfg_data;

    data_init #(.SENSOR_PROFILE(PROFILE)) dut (
        .sys_clk(sys_clk), .sys_rst_n(sys_rst_n), .cfg_end(cfg_end),
        .cfg_start(cfg_start), .cfg_data(cfg_data), .cfg_done(cfg_done)
    );
    always #18.5 sys_clk = ~sys_clk;

    task chk(input integer idx, input [23:0] exp);
        begin
            if (dut.cfg_data_reg[idx] !== exp) begin
                $display("FAIL profile=%0d idx=%0d got=%06x exp=%06x",
                         PROFILE, idx, dut.cfg_data_reg[idx], exp);
                $fatal;
            end
        end
    endtask

    initial begin
        #100 sys_rst_n = 1;
        #100;
        chk(29,  (PROFILE==3) ? 24'h3A18_04 : 24'h3A18_00);
        chk(30,  (PROFILE==3) ? 24'h3A19_00 : 24'h3A19_F8);
        chk(230, (PROFILE>=2) ? 24'h3A02_04 : 24'h3A02_17);
        chk(231, (PROFILE>=2) ? 24'h3A03_C0 : 24'h3A03_10);
        chk(232, (PROFILE>=2) ? 24'h3A14_04 : 24'h3A14_17);
        chk(233, (PROFILE>=2) ? 24'h3A15_C0 : 24'h3A15_10);
        chk(248, (PROFILE==3) ? 24'h3503_00 :
                 (PROFILE==2) ? 24'h3503_06 : 24'h3503_07);
        chk(249, 24'h3500_00);
        chk(250, (PROFILE==1) ? 24'h3501_26 : 24'h3501_4C);
        chk(251, 24'h3502_00);
        chk(252, 24'h350A_00);
        chk(253, 24'h350B_10);
        $display("PROFILE %0d PASS", PROFILE);
        $finish;
    end
endmodule
```

Run:
```bash
cd scripts
iverilog -g2005 -Ptb_data_init_profile.PROFILE=0 -o t_prof.vvp tb_data_init_profile.v ../rtl/camera/data_init.v
```
Expected: **FAIL** — `SENSOR_PROFILE` 不是 `data_init` 的参数。

- [ ] **Step 2：在 `data_init.v` 加档位参数**

在 `module data_init(...)` 的参数区加：
```verilog
parameter SENSOR_PROFILE = 0; // 0=P0 baseline, 1=P1 low exposure, 2=P2 AEC+manual AGC, 3=P3 full auto
localparam [7:0] AE3503     = (SENSOR_PROFILE==3) ? 8'h00 :
                              (SENSOR_PROFILE==2) ? 8'h06 : 8'h07;
localparam [7:0] EXP_HI     = (SENSOR_PROFILE==1) ? 8'h26 : 8'h4C;
localparam [7:0] MAXEXP_HI  = (SENSOR_PROFILE>=2) ? 8'h04 : 8'h17;
localparam [7:0] MAXEXP_LO  = (SENSOR_PROFILE>=2) ? 8'hC0 : 8'h10;
localparam [7:0] AGC_HI     = (SENSOR_PROFILE==3) ? 8'h04 : 8'h00;
localparam [7:0] AGC_LO     = (SENSOR_PROFILE==3) ? 8'h00 : 8'hF8;
```

把既有表项改为条件赋值（保持索引不变）：
```verilog
assign cfg_data_reg[ 29] = {16'h3A18, AGC_HI};
assign cfg_data_reg[ 30] = {16'h3A19, AGC_LO};
assign cfg_data_reg[230] = {16'h3A02, MAXEXP_HI};
assign cfg_data_reg[231] = {16'h3A03, MAXEXP_LO};
assign cfg_data_reg[232] = {16'h3A14, MAXEXP_HI};
assign cfg_data_reg[233] = {16'h3A15, MAXEXP_LO};
assign cfg_data_reg[248] = {16'h3503, AE3503};
assign cfg_data_reg[249] = 24'h3500_00;
assign cfg_data_reg[250] = {16'h3501, EXP_HI};
assign cfg_data_reg[251] = 24'h3502_00;
assign cfg_data_reg[252] = 24'h350A_00;
assign cfg_data_reg[253] = 24'h350B_10;
```
（删除原来 248–253 的硬编码行，避免重复驱动。）

- [ ] **Step 3：跑四档单测**

Run:
```bash
cd scripts
for p in 0 1 2 3; do
  iverilog -g2005 -Ptb_data_init_profile.PROFILE=$p -o t_prof.vvp tb_data_init_profile.v ../rtl/camera/data_init.v && vvp t_prof.vvp
done
```
Expected: 四行 `PROFILE 0..3 PASS`。

- [ ] **Step 4：提交**

```bash
git add rtl/camera/data_init.v scripts/tb_data_init_profile.v
GIT_AUTHOR_NAME="LiaoZiqi-GZFLS" GIT_AUTHOR_EMAIL="108562065+LiaoZiqi-GZFLS@users.noreply.github.com" \
GIT_COMMITTER_NAME="LiaoZiqi-GZFLS" GIT_COMMITTER_EMAIL="108562065+LiaoZiqi-GZFLS@users.noreply.github.com" \
git commit -m "feat(camera): add SENSOR_PROFILE A/B switch with white-box unit test" -- rtl/camera/data_init.v scripts/tb_data_init_profile.v
```

---

### Task 3：P1 降曝光对照（确认光晕成因）

**Files:** `rtl/camera/data_init.v`（只改默认档位）

- [ ] **Step 1：切到 P1 并构建**

把 `data_init.v` 的 `parameter SENSOR_PROFILE = 0;` 改为 `= 1;`，然后：
```bash
/c/Pango/PDS_2025.2-ads/bin/pds_shell.exe -file scripts/run_flow2.tcl > run_p1.log 2>&1
tail -1 run_p1.log
grep -nE "STA-3009|SDC-2030" run_p1.log
grep -nE "dev_map.*successfully" run_p1.log
```
Expected: `=== CAM2LCD2 FLOW DONE ===`，无 STA/SDC 报错，dev_map 成功。

- [ ] **Step 2：烧 P1（用户同意后）**

```bash
cmd //c flash.bat
```
Expected: `The done bit is 1`。

- [ ] **Step 3：强光/暗场对照**

同一物体、同一光源距离，记录：
- 强光高光区色块是否消失/明显缩小；
- 暗场亮度/偏色变化。

判定：
- **色块消失/明显缩小** → 过曝饱和确认，进入 Task 4；
- **色块基本不变** → 不是纯曝光问题，执行 Step 4。

- [ ] **Step 4（仅当色块不变）：彩条隔离**

把 `cfg_data_reg[239]` 从 `24'h503D_00` 改为 `24'h503D_80`，用 `SENSOR_PROFILE=1` 再构建/烧板：
- 彩条干净 → 色块来自光学/ISP；停止 RTL 方案，报告并转光学/安装检查；
- 彩条也花 → 查 DVP 链路/供电；停止本阶段。

完成后把 `0x503D` 改回 `00`。

- [ ] **Step 5：记录结果**

把 P1 的构建日志名、烧写时间、样张文件名、色块/暗场观察写入 `logs/p1_result.txt`。

---

### Task 4：P2/P3 对照并定最终档

**Files:** `rtl/camera/data_init.v`、`DELIVERY_REPORT.md`

- [ ] **Step 1：P2 构建/烧板/记录**

`SENSOR_PROFILE = 2;` → 构建 `run_p2.log` → 烧板 → 强光/暗场/室内/室外样张 + 遥测：
```bash
python -u -c "import serial,time; s=serial.Serial('COM7',115200,timeout=1); t=time.time();\nwhile time.time()-t<10: print(s.readline().decode('ascii','replace'),end='')" > logs/p2_uart.log
```
记录：强光色块、暗场亮度/彩噪、AEC 呼吸、`H/L/F/pL` 稳定性。

- [ ] **Step 2：P3 构建/烧板/记录**

`SENSOR_PROFILE = 3;` → `run_p3.log` → 烧板 → 同样记录。重点看暗场彩噪是否可接受、强光是否仍过曝。

- [ ] **Step 3：选最终档**

选择规则：
- 强光色块都消失，且暗场彩噪可接受 → 选 **P3**（自适应范围最大）；
- 暗场彩噪不可接受 → 选 **P2**（AEC 自动、增益固定 1x）；
- 两档都不行 → 记录现象，回到 spec §5.3/§5.4 调整 AEC 目标/AGC 上限/AWB。

把 `SENSOR_PROFILE` 固定为最终值，并在 `data_init.v` 注释写明选择依据。

- [ ] **Step 4：更新交付报告并提交**

在 `DELIVERY_REPORT.md` §8 更新：曝光/AWB 档位、强光/暗场结论、样张/日志名。

```bash
git add rtl/camera/data_init.v DELIVERY_REPORT.md
git commit -m "feat(camera): select exposure/AGC profile after A/B" -- rtl/camera/data_init.v DELIVERY_REPORT.md
```

---

## Phase 2：5:4 双线性缩放 + 16:9 黑边

### Task 5：缩放黄金模型 + 失败测试

**Files:**
- Create: `scripts/golden_scale.py`
- Create: `scripts/tb_scale_bilinear.v`

- [ ] **Step 1：写黄金模型**

Create `scripts/golden_scale.py`（纯 Python，无 numpy 依赖）：
```python
#!/usr/bin/env python3
import argparse

def e5(v): return (v << 3) | (v >> 2)
def e6(v): return (v << 2) | (v >> 4)
def bl(a, b, w): return (a * (4 - w) + b * w + 2) >> 2

def blend_pix(a, b, w):
    r = bl(e5((a >> 11) & 31), e5((b >> 11) & 31), w)
    g = bl(e6((a >> 5) & 63),  e6((b >> 5) & 63),  w)
    blu = bl(e5(a & 31),       e5(b & 31),         w)
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (blu >> 3)

def gen(in_w, in_h):
    m = []
    for y in range(in_h):
        for x in range(in_w):
            r = (x * 3 + y * 5) & 31
            g = (x * 7 + y * 3) & 63
            b = (x * 5 + y * 11) & 31
            m.append((r << 11) | (g << 5) | b)
    return m

def scale(src, in_w, in_h, out_w, out_h):
    dst = []
    for oy in range(out_h):
        sy = oy * 5
        y0, wy = sy >> 2, sy & 3
        y1 = min(y0 + 1, in_h - 1)
        for ox in range(out_w):
            sx = ox * 5
            x0, wx = sx >> 2, sx & 3
            x1 = min(x0 + 1, in_w - 1)
            p00 = src[y0 * in_w + x0]; p01 = src[y0 * in_w + x1]
            p10 = src[y1 * in_w + x0]; p11 = src[y1 * in_w + x1]
            h0 = blend_pix(p00, p01, wx)
            h1 = blend_pix(p10, p11, wx)
            dst.append(blend_pix(h0, h1, wy))
    return dst

ap = argparse.ArgumentParser()
ap.add_argument('--in_w', type=int, default=1280)
ap.add_argument('--in_h', type=int, default=720)
ap.add_argument('--out_w', type=int, default=1024)
ap.add_argument('--out_h', type=int, default=576)
a = ap.parse_args()
src = gen(a.in_w, a.in_h)
dst = scale(src, a.in_w, a.in_h, a.out_w, a.out_h)
with open('scale_in.hex', 'w') as f:
    for v in src: f.write(f'{v:04x}\n')
with open('scale_golden.hex', 'w') as f:
    for v in dst: f.write(f'{v:04x}\n')
print(f'IN={len(src)} OUT={len(dst)} expect={a.out_w*a.out_h}')
```

Generate the small vectors first:
```bash
cd scripts
python3 golden_scale.py --in_w 80 --in_h 60 --out_w 64 --out_h 48
```
Expected: `IN=4800 OUT=3072 expect=3072`。

- [ ] **Step 2：写失败 testbench**

Create `scripts/tb_scale_bilinear.v`:
```verilog
`timescale 1ns/1ps
module tb_scale_bilinear;
    parameter IN_W = 80, IN_H = 60, OUT_W = 64, OUT_H = 48;
    parameter SKIP_GOLDEN = 0;

    reg clk = 0, rst_n = 0, frame_rst = 0, de_in = 0;
    reg [15:0] pix_in = 0;
    wire de_out, pix_out;
    reg [15:0] in_mem  [0:IN_W*IN_H-1];
    reg [15:0] gold    [0:OUT_W*OUT_H-1];
    reg [15:0] out_mem [0:OUT_W*OUT_H-1];

    video_scale_bilinear #(.IN_W(IN_W), .IN_H(IN_H), .OUT_W(OUT_W), .OUT_H(OUT_H)) dut (
        .clk(clk), .rst_n(rst_n), .frame_rst(frame_rst),
        .de_in(de_in), .pix_in(pix_in), .de_out(de_out), .pix_out(pix_out)
    );
    always #11.9 clk = ~clk; // ~42MHz

    integer i, l, x, outp, line_px, out_lines, errs;
    initial begin
        $readmemh("scale_in.hex", in_mem);
        if (!SKIP_GOLDEN) $readmemh("scale_golden.hex", gold);
        outp = 0; out_lines = 0; line_px = 0; errs = 0;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);
        frame_rst = 1; @(posedge clk); frame_rst = 0;
        repeat (5) @(posedge clk);
        for (l = 0; l < IN_H; l = l + 1) begin
            for (x = 0; x < IN_W; x = x + 1) begin
                de_in = 1; pix_in = in_mem[l*IN_W + x];
                @(posedge clk); #1;
                if (de_out) begin
                    if (outp < OUT_W*OUT_H) out_mem[outp] = pix_out;
                    outp = outp + 1; line_px = line_px + 1;
                end
            end
            de_in = 0;
            repeat (40) @(posedge clk);
            // drain outputs during blanking
            #1;
            while (de_out) begin
                if (outp < OUT_W*OUT_H) out_mem[outp] = pix_out;
                outp = outp + 1; line_px = line_px + 1;
                @(posedge clk); #1;
            end
            if (line_px != 0) begin
                if (line_px != OUT_W) begin
                    $display("FAIL line %0d px=%0d exp=%0d", out_lines, line_px, OUT_W);
                    errs = errs + 1;
                end
                out_lines = out_lines + 1; line_px = 0;
            end
        end
        repeat (3000) @(posedge clk); #1;
        while (de_out) begin
            if (outp < OUT_W*OUT_H) out_mem[outp] = pix_out;
            outp = outp + 1; line_px = line_px + 1;
            @(posedge clk); #1;
        end
        if (line_px != 0) begin
            if (line_px != OUT_W) begin
                $display("FAIL tail line px=%0d exp=%0d", line_px, OUT_W);
                errs = errs + 1;
            end
            out_lines = out_lines + 1; line_px = 0;
        end
        $display("OUT_PIX=%0d OUT_LINES=%0d exp_pix=%0d exp_lines=%0d",
                 outp, out_lines, OUT_W*OUT_H, OUT_H);
        if (outp != OUT_W*OUT_H || out_lines != OUT_H) errs = errs + 1;
        if (!SKIP_GOLDEN) begin
            for (i = 0; i < OUT_W*OUT_H; i = i + 1)
                if (out_mem[i] !== gold[i]) begin
                    if (errs < 8)
                        $display("MISMATCH i=%0d got=%04x exp=%04x", i, out_mem[i], gold[i]);
                    errs = errs + 1;
                end
        end
        if (errs == 0) $display("SCALE PASS");
        else           $display("SCALE FAIL errs=%0d", errs);
        $finish;
    end
endmodule
```

Run (module absent):
```bash
iverilog -g2005 -o t_scale.vvp tb_scale_bilinear.v ../rtl/video_scale_bilinear.v
```
Expected: **FAIL** — `video_scale_bilinear` 未定义。

---

### Task 6：实现缩放模块

**Files:** Create `rtl/video_scale_bilinear.v`

- [ ] **Step 1：写模块（参考实现）**

```verilog
`timescale 1ns/1ps
// 5:4 bilinear downscaler, RGB565 in/out.
// Input : 1280 px per line, continuous de_in envelope, pixel_clk.
// Output: 1024 px per line, continuous de_out envelope, 576 lines per frame.
module video_scale_bilinear #(
    parameter IN_W  = 1280,
    parameter IN_H  = 720,
    parameter OUT_W = 1024,
    parameter OUT_H = 576
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        frame_rst,
    input  wire        de_in,
    input  wire [15:0] pix_in,
    output reg         de_out,
    output reg  [15:0] pix_out
);
    reg [15:0] lb0 [0:OUT_W-1];
    reg [15:0] lb1 [0:OUT_W-1];
    reg [15:0] lb2 [0:OUT_W-1];

    function [7:0] e5(input [4:0] v); e5 = {v, v[4:2]}; endfunction
    function [7:0] e6(input [5:0] v); e6 = {v, v[5:4]}; endfunction
    function [7:0] bl(input [7:0] a, input [7:0] b, input [1:0] w);
        bl = (a * (4 - w) + b * w + 2) >> 2;
    endfunction
    function [15:0] bp(input [15:0] a, input [15:0] b, input [1:0] w);
        reg [7:0] r, g, bb;
        begin
            r  = bl(e5(a[15:11]), e5(b[15:11]), w);
            g  = bl(e6(a[10:5]),  e6(b[10:5]),  w);
            bb = bl(e5(a[4:0]),   e5(b[4:0]),   w);
            bp = {r[7:3], g[7:2], bb[7:3]};
        end
    endfunction

    reg        de_d;
    reg [10:0] in_x;
    reg [9:0]  in_line;
    reg [15:0] prev_pix;
    reg [15:0] h_pos;
    reg [10:0] h_x;
    reg [1:0]  wr_sel, prev_sel;

    reg        done;
    reg [9:0]  done_line;
    reg [1:0]  done_cur, done_prev;

    reg [15:0] v_pos;
    reg [9:0]  out_line;

    wire [15:0] h_x1 = (h_pos + 16'd3) >> 2;
    wire [15:0] h_x0 = h_pos >> 2;
    wire [1:0]  h_w  = h_pos[1:0];
    wire        h_go = de_in && (h_x < OUT_W) && (h_x1 == {5'd0, in_x});
    wire [15:0] h_src0 = (h_x0 == {5'd0, in_x}) ? pix_in : prev_pix;
    wire [15:0] h_pix  = bp(h_src0, pix_in, h_w);

    wire [15:0] v_y1 = (v_pos + 16'd3) >> 2;
    wire [1:0]  v_w  = v_pos[1:0];

    // horizontal pass (write buffer wr_sel)
    always @(posedge clk) begin
        if (!rst_n) begin
            de_d <= 0; in_x <= 0; in_line <= 0; prev_pix <= 0;
            h_pos <= 0; h_x <= 0; wr_sel <= 0; prev_sel <= 0;
            done <= 0; done_line <= 0; done_cur <= 0; done_prev <= 0;
        end else if (frame_rst) begin
            de_d <= 0; in_x <= 0; in_line <= 0; prev_pix <= 0;
            h_pos <= 0; h_x <= 0; wr_sel <= 0; prev_sel <= 0;
            done <= 0; done_line <= 0; done_cur <= 0; done_prev <= 0;
        end else begin
            de_d <= de_in;
            done <= 1'b0;
            if (de_in) begin
                if (!de_d) begin
                    // first pixel of a line: out0 = src0
                    in_x <= 11'd1;
                    prev_pix <= pix_in;
                    h_pos <= 16'd5;
                    h_x <= 11'd1;
                    case (wr_sel)
                        2'd0: lb0[0] <= pix_in;
                        2'd1: lb1[0] <= pix_in;
                        2'd2: lb2[0] <= pix_in;
                    endcase
                end else begin
                    prev_pix <= pix_in;
                    in_x <= in_x + 11'd1;
                    if (h_go) begin
                        case (wr_sel)
                            2'd0: lb0[h_x[9:0]] <= h_pix;
                            2'd1: lb1[h_x[9:0]] <= h_pix;
                            2'd2: lb2[h_x[9:0]] <= h_pix;
                        endcase
                        h_x <= h_x + 11'd1;
                        h_pos <= h_pos + 16'd5;
                    end
                    if (in_x == IN_W-1) begin
                        done <= 1'b1;
                        done_line <= in_line;
                        done_cur <= wr_sel;
                        done_prev <= prev_sel;
                        prev_sel <= wr_sel;
                        wr_sel <= (wr_sel == 2'd2) ? 2'd0 : wr_sel + 2'd1;
                        in_line <= (in_line == IN_H-1) ? 10'd0 : in_line + 1;
                    end
                end
            end
        end
    end

    // vertical pass + output streaming
    reg [1:0]  ost;       // 0 idle, 1 read[0], 2 run, 3 last
    reg [9:0]  ox;
    reg [1:0]  oa, ob, ow;
    reg [15:0] ra, rb;

    always @(posedge clk) begin
        if (!rst_n || frame_rst) begin
            ost <= 0; ox <= 0; oa <= 0; ob <= 0; ow <= 0;
            ra <= 0; rb <= 0; de_out <= 0; pix_out <= 0;
            v_pos <= 0; out_line <= 0;
        end else begin
            de_out <= 1'b0;
            case (ost)
                2'd0: begin
                    if (done && (v_y1 == {6'd0, done_line}) && (out_line < OUT_H)) begin
                        oa <= (v_w == 2'd0) ? done_cur : done_prev;
                        ob <= done_cur;
                        ow <= v_w;
                        ox <= 10'd0;
                        ost <= 2'd1;
                        v_pos <= v_pos + 16'd5;
                    end
                end
                2'd1: begin
                    case (oa)
                        2'd0: ra <= lb0[0];
                        2'd1: ra <= lb1[0];
                        2'd2: ra <= lb2[0];
                    endcase
                    case (ob)
                        2'd0: rb <= lb0[0];
                        2'd1: rb <= lb1[0];
                        2'd2: rb <= lb2[0];
                    endcase
                    ox <= 10'd1;
                    ost <= 2'd2;
                end
                2'd2: begin
                    case (oa)
                        2'd0: ra <= lb0[ox];
                        2'd1: ra <= lb1[ox];
                        2'd2: ra <= lb2[ox];
                    endcase
                    case (ob)
                        2'd0: rb <= lb0[ox];
                        2'd1: rb <= lb1[ox];
                        2'd2: rb <= lb2[ox];
                    endcase
                    pix_out <= bp(ra, rb, ow);
                    de_out <= 1'b1;
                    if (ox == OUT_W-1) ost <= 2'd3;
                    else ox <= ox + 10'd1;
                end
                2'd3: begin
                    pix_out <= bp(ra, rb, ow);
                    de_out <= 1'b1;
                    out_line <= out_line + 10'd1;
                    ost <= 2'd0;
                end
            endcase
        end
    end
endmodule
```

- [ ] **Step 2：跑小图黄金对比**

```bash
cd scripts
iverilog -g2005 -o t_scale.vvp tb_scale_bilinear.v ../rtl/video_scale_bilinear.v && vvp t_scale.vvp
```
Expected: `OUT_PIX=3072 OUT_LINES=48 ...` + `SCALE PASS`。

- [ ] **Step 3：跑全尺寸计数**

```bash
python3 golden_scale.py
iverilog -g2005 -Ptb_scale_bilinear.IN_W=1280 -Ptb_scale_bilinear.IN_H=720 \
  -Ptb_scale_bilinear.OUT_W=1024 -Ptb_scale_bilinear.OUT_H=576 \
  -Ptb_scale_bilinear.SKIP_GOLDEN=1 -o t_scale_full.vvp \
  tb_scale_bilinear.v ../rtl/video_scale_bilinear.v && vvp t_scale_full.vvp
```
Expected: `OUT_PIX=589824 OUT_LINES=576` + `SCALE PASS`。

- [ ] **Step 4：提交**

```bash
git add rtl/video_scale_bilinear.v scripts/golden_scale.py scripts/tb_scale_bilinear.v
git commit -m "feat(video): add 5:4 bilinear scaler with golden-model test" -- rtl/video_scale_bilinear.v scripts/golden_scale.py scripts/tb_scale_bilinear.v
```

---

### Task 7：顶层集成缩放（阶段 2，不含降噪）

**Files:** `rtl/cam2lcd2_top.v`、`rtl/cam_dbg.v`、`scripts/run_flow2.tcl`

- [ ] **Step 1：`run_flow2.tcl` 加入新模块**

在 `add_design "$root/rtl/video_scale_down.v"` 之后加：
```tcl
add_design "$root/rtl/video_scale_bilinear.v"
```

- [ ] **Step 2：顶层例化缩放器**

先确认 `frame_sof` 已改为由 `cam_de16` 生成（见 Step 3），**并把缩放器实例放在 `frame_sof` 生成块之后**（Verilog-2005 需要先声明后使用）。在 `cmos_8_16bit u_cmos16` 与 `frame_sof` 块之后加入：
```verilog
wire        scale_de;
wire [15:0] scale_pix;
video_scale_bilinear #(
    .IN_W(1280), .IN_H(720), .OUT_W(1024), .OUT_H(576)
) u_scale (
    .clk(cam_pixel_clk), .rst_n(rst_n), .frame_rst(frame_sof),
    .de_in(cam_de16), .pix_in(cam_data16),
    .de_out(scale_de), .pix_out(scale_pix)
);
```
注意：`frame_sof` 必须已改为由 `cam_de16` 生成（见 Step 3），否则例化顺序上先声明后使用。

- [ ] **Step 3：改 frame_sof / 写侧 / framebuf**

- `frame_sof` 的 blank 计数与 `line_no` 里的 `cam_de1024` 改成 `cam_de16`；`short_cnt` 监视 `scale_de`（并用一个 1024 计数器判断短行）。
- **保留** `col_cnt`/`cam_de1024` 作为 `SCALE_BYPASS=1` 的回退路径；正常模式不再用它作为写使能。
- framebuf 例化改：
```verilog
.V_NUM ( SCALE_BYPASS ? 12'd720 : 12'd576 ),
```
- 写信号改：
```verilog
wire wr_en_m   = TEST_PATTERN ? t_env : (SCALE_BYPASS ? cam_de1024 : scale_de);
wire [15:0] wr_data_m = TEST_PATTERN ? t_data : (SCALE_BYPASS ? cam_data16 : scale_pix);
wire wr_fsync_m = TEST_PATTERN ? t_sof_p : frame_sof;
```
- 顶层参数区加：
```verilog
parameter SCALE_BYPASS = 0;
```

- [ ] **Step 4：读窗口（阶段 2）**

- 普通模式：`rd_en_win = de_reg && (y_act >= 12) && (y_act < 588);`
- `SCALE_BYPASS=1`：`rd_en_win = de_reg;`
- framebuf `.rd_en(rd_en_win)`，`.rd_fsync(vs_reg)` 不变。
- 面板 DE 仍用 `de_o`，黑边期间 `de_o=0`；把 RGB 输出在 `de_o=0` 时置 0。

- [ ] **Step 5：TEST_PATTERN 行数**

把 `t_line` 的 720 回卷改为 `SCALE_BYPASS ? 720 : 576`，`t_sof` 同步；`t_env` 仍是 1024 像素包络。

- [ ] **Step 6：遥测口径**

`cam_dbg` 的 `cam_de` 接 `wr_en_m`（或 `scale_de`），`short_cnt` 按缩放器输出统计；注释/A-F 判据更新为：
- 普通：`A/F = 576×4 = 2304`，`R/V = 2304`；
- 旁路：`2880/2400`。

- [ ] **Step 7：编译/仿真/构建**

```bash
cd scripts
iverilog -g2005 -o t_scale.vvp tb_scale_bilinear.v ../rtl/video_scale_bilinear.v && vvp t_scale.vvp
cd ..
/c/Pango/PDS_2025.2-ads/bin/pds_shell.exe -file scripts/run_flow2.tcl > run_scale.log 2>&1
tail -1 run_scale.log
grep -nE "stuck at constant|dangling|STA-3009|SDC-2030" run_scale.log
```
Expected: 仿真 PASS；构建 DONE；闸门干净。

- [ ] **Step 8：提交**

```bash
git add rtl/cam2lcd2_top.v rtl/cam_dbg.v scripts/run_flow2.tcl
git commit -m "feat(video): integrate 5:4 scaler and 16:9 letterbox" -- rtl/cam2lcd2_top.v rtl/cam_dbg.v scripts/run_flow2.tcl
```

---

### Task 8：缩放下板验证

**Files:** 无代码改动；日志/样张。

- [ ] **Step 1：构建/烧板（用户同意后）**

`run_scale.log` 通过三闸门后：
```bash
cmd //c flash.bat
```
Expected: `The done bit is 1`。

- [ ] **Step 2：上板判据**

- 全视野：原先被裁掉的左右/上下边缘可见；
- 黑白网格比例正确（圆不变椭圆、方格不变长方形）；
- 上下黑边各 12 行（用标记尺/像素计数确认）；
- 无回卷/撕裂/闪烁；
- 遥测：`A/F≈2304`、`R/V≈2304`、`S=0`、显示帧率约 60.8Hz。

- [ ] **Step 3：记录并提交**

把日志/样张/遥测写入 `DELIVERY_REPORT.md` 的阶段性记录，并提交（可与 Task 7 合并提交，若上板判据全过）。

---

## Phase 3：3×3 高斯降噪 + KEY1

### Task 9：高斯黄金模型 + 失败测试

**Files:**
- Create: `scripts/golden_gauss.py`
- Create: `scripts/tb_gauss3x3.v`

- [ ] **Step 1：写黄金模型**

Create `scripts/golden_gauss.py`（纯 Python）：
```python
#!/usr/bin/env python3
# 64x48 RGB888 impulse/noise image, 3x3 Gaussian [1 2 1;2 4 2;1 2 1]/16,
# edge replication, one-line delayed output.
W, H = 64, 48
K = [[1,2,1],[2,4,2],[1,2,1]]

def clamp(v): return 0 if v < 0 else (255 if v > 255 else v)

def gen():
    img = []
    for y in range(H):
        for x in range(W):
            r = (x * 4 + y * 3) & 255
            g = (x * 2 + y * 7) & 255
            b = (x * 9 + y * 5) & 255
            if (x == 20 and y == 15): r, g, b = 255, 255, 255
            if (x == 40 and y == 30): r, g, b = 0, 0, 0
            img.append((r << 16) | (g << 8) | b)
    return img

def gauss(img):
    out = []
    for y in range(H):
        for x in range(W):
            acc = [0, 0, 0]
            for ky in range(3):
                yy = min(max(y + ky - 1, 0), H - 1)
                for kx in range(3):
                    xx = min(max(x + kx - 1, 0), W - 1)
                    p = img[yy * W + xx]
                    w = K[ky][kx]
                    acc[0] += ((p >> 16) & 255) * w
                    acc[1] += ((p >> 8) & 255) * w
                    acc[2] += (p & 255) * w
            r = clamp((acc[0] + 8) >> 4)
            g = clamp((acc[1] + 8) >> 4)
            b = clamp((acc[2] + 8) >> 4)
            out.append((r << 16) | (g << 8) | b)
    return out

src = gen(); dst = gauss(src)
with open('gauss_in.hex', 'w') as f:
    for v in src: f.write(f'{v:06x}\n')
with open('gauss_golden.hex', 'w') as f:
    for v in dst: f.write(f'{v:06x}\n')
print(f'IN={len(src)} OUT={len(dst)}')
```

Run:
```bash
cd scripts
python3 golden_gauss.py
```
Expected: `IN=3072 OUT=3072`。

- [ ] **Step 2：写失败 testbench**

Create `scripts/tb_gauss3x3.v`:
```verilog
`timescale 1ns/1ps
module tb_gauss3x3;
    parameter W = 64, H = 48;
    reg clk = 0, rst_n = 0, frame_rst = 0, de_in = 0, enable = 1;
    reg [23:0] pix_in = 0;
    wire de_out;
    wire [23:0] pix_out;
    reg [23:0] in_mem  [0:W*H-1];
    reg [23:0] gold    [0:W*H-1];
    reg [23:0] out_mem [0:W*H-1];

    video_gauss3x3 #(.W(W), .LINE_COUNT(H)) dut (
        .clk(clk), .rst_n(rst_n), .frame_rst(frame_rst),
        .de_in(de_in), .pix_in(pix_in), .enable(enable),
        .de_out(de_out), .pix_out(pix_out)
    );
    always #9.63 clk = ~clk; // 51.9MHz

    integer i, l, x, outp, errs;
    initial begin
        $readmemh("gauss_in.hex", in_mem);
        $readmemh("gauss_golden.hex", gold);
        outp = 0; errs = 0;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);
        frame_rst = 1; @(posedge clk); frame_rst = 0;
        repeat (5) @(posedge clk);
        for (l = 0; l < H; l = l + 1) begin
            for (x = 0; x < W; x = x + 1) begin
                de_in = 1; pix_in = in_mem[l*W + x];
                @(posedge clk);
                if (de_out) begin
                    if (outp < W*H) out_mem[outp] = pix_out;
                    outp = outp + 1;
                end
            end
            de_in = 0;
            repeat (20) @(posedge clk);
            while (de_out) begin
                if (outp < W*H) out_mem[outp] = pix_out;
                outp = outp + 1;
                @(posedge clk);
            end
        end
        repeat (2000) @(posedge clk); // flush line
        while (de_out) begin
            if (outp < W*H) out_mem[outp] = pix_out;
            outp = outp + 1;
            @(posedge clk);
        end
        $display("OUT=%0d exp=%0d", outp, W*H);
        if (outp != W*H) errs = errs + 1;
        for (i = 0; i < W*H; i = i + 1)
            if (out_mem[i] !== gold[i]) begin
                if (errs < 8) $display("MISMATCH i=%0d got=%06x exp=%06x", i, out_mem[i], gold[i]);
                errs = errs + 1;
            end
        if (errs == 0) $display("GAUSS PASS");
        else           $display("GAUSS FAIL errs=%0d", errs);
        $finish;
    end
endmodule
```

Run (module absent):
```bash
iverilog -g2005 -o t_gauss.vvp tb_gauss3x3.v ../rtl/video_gauss3x3.v
```
Expected: **FAIL** — `video_gauss3x3` 未定义。

---

### Task 10：实现高斯模块

**Files:** Create `rtl/video_gauss3x3.v`

- [ ] **Step 1：按以下契约实现**

接口：
```verilog
module video_gauss3x3 #(
    parameter W = 1024,
    parameter LINE_COUNT = 576,
    parameter PIX_W = 24
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire              frame_rst, // display vsync / frame start
    input  wire              flush_start, // top pulses at panel line 587 active start
    input  wire              de_in,
    input  wire [PIX_W-1:0]  pix_in,
    input  wire              enable,    // 1 = filtered, 0 = delayed bypass
    output reg               de_out,
    output reg  [PIX_W-1:0]  pix_out
);
```
实现要求：
- 3 块 `W×24` 行缓冲（ring，写当前行，读上两行）；3 像素移位寄存器形成 3×3 窗口。
- 输出行 = 输入行 - 1；`de_out` 比 `de_in` 晚一行、晚 1 像素（3 抽头窗口固有），输出仍为每行 1024 像素。
- 核：`(p00 + 2*p01 + p10 + 2*p11 + 4*p12 + p20 + 2*p21 + p22 + 8) >> 4`？注意：正确核为
  `[1 2 1; 2 4 2; 1 2 1]`，即
  `p00 + 2p01 + p02 + 2p10 + 4p11 + 2p12 + p20 + 2p21 + p22`，加 8 右移 4；三通道独立、饱和。
- 首行：上抽头用当前行复制；末行：在 576 行输入结束后执行 **flush**：用最后两行缓冲（574/575）计算最后一行 575，下抽头用第 575 行复制；flush 必须等 `flush_start`（顶层在面板第 587 行 active 起点发出的脉冲）后再开始输出，保证最后一行完整落在第 587 行、上下黑边保持 12/12。
- `enable=0`：输出仍走同样的行/像素延迟，只把滤波结果换成中心像素（bypass）。
- `frame_rst` 清行计数/ring；`LINE_COUNT=576` 时 flush 后等待下一次 `frame_rst`。

参考实现核心（三行移位寄存器 + 卷积；R/G/B 三通道各做一遍）：
```verilog
    // p00..p22 are the 3x3 window for center x-1:
    //   A (row y-1) = a2,a1,a0 ; B (row y) = b2,b1,b0 ; C (row y+1, input) = c2,c1,c0
    wire [23:0] p00=a2, p01=a1, p02=a0;
    wire [23:0] p10=b2, p11=b1, p12=b0;
    wire [23:0] p20=c2, p21=c1, p22=c0;

    function [7:0] ch(input [23:0] p, input [1:0] s);
        case (s) 2'd0: ch=p[23:16]; 2'd1: ch=p[15:8]; default: ch=p[7:0]; endcase
    endfunction
    function [7:0] sat(input integer v);
        sat = (v < 0) ? 0 : (v > 255) ? 255 : v[7:0];
    endfunction

    wire [23:0] gauss = {
        sat((ch(p00,0)+2*ch(p01,0)+ch(p02,0)+2*ch(p10,0)+4*ch(p11,0)+2*ch(p12,0)
             +ch(p20,0)+2*ch(p21,0)+ch(p22,0)+8)>>4),
        sat((ch(p00,1)+2*ch(p01,1)+ch(p02,1)+2*ch(p10,1)+4*ch(p11,1)+2*ch(p12,1)
             +ch(p20,1)+2*ch(p21,1)+ch(p22,1)+8)>>4),
        sat((ch(p00,2)+2*ch(p01,2)+ch(p02,2)+2*ch(p10,2)+4*ch(p11,2)+2*ch(p12,2)
             +ch(p20,2)+2*ch(p21,2)+ch(p22,2)+8)>>4)
    };

    // line start: write pixel0 to lb[wr_sel][0];
    //             preload a2=a1=a0=A[0], b2=b1=b0=B[0], c2=c1=c0=pix_in;
    // each input pixel x (x=0..W-1):
    //   write pix_in -> lb[wr_sel][x];
    //   read A[x], B[x] from the two older buffers (ring selects);
    //   shift: a2<=a1; a1<=a0; a0<=A[x];  b...;  c2<=c1; c1<=c0; c0<=pix_in;
    //   if (x >= 1) begin de_out<=1; pix_out <= enable ? gauss : p11; end
    // after x==W-1: one extra cycle, shift with the right tap replicated
    //              (a0<=a1, b0<=b1, c0<=c1) and emit center W-1.
    // line end: rotate wr_sel; in_line++
    // in_line==LINE_COUNT: enter FLUSH (read lb[574]/lb[575], C=lb[575],
    //                       emit row 575, then wait for frame_rst).
```

- [ ] **Step 2：跑单测**

```bash
cd scripts
iverilog -g2005 -o t_gauss.vvp tb_gauss3x3.v ../rtl/video_gauss3x3.v && vvp t_gauss.vvp
```
Expected: `OUT=3072 exp=3072` + `GAUSS PASS`。

- [ ] **Step 3：提交**

```bash
git add rtl/video_gauss3x3.v scripts/golden_gauss.py scripts/tb_gauss3x3.v
git commit -m "feat(video): add 3x3 Gaussian denoiser with golden-model test" -- rtl/video_gauss3x3.v scripts/golden_gauss.py scripts/tb_gauss3x3.v
```

---

### Task 11：顶层集成降噪 + 黑边重对齐 + KEY1/LED1

**Files:** `rtl/cam2lcd2_top.v`、`constraints/cam2lcd2.fdc`、`scripts/run_flow2.tcl`

- [ ] **Step 1：565→888 位复制**

把：
```verilog
r_r <= {rgb565[15:11], 3'd0};
g_r <= {rgb565[10:5],  2'd0};
b_r <= {rgb565[4:0],   3'd0};
```
改为：
```verilog
wire [7:0] r8 = {rgb565[15:11], rgb565[13:11]};
wire [7:0] g8 = {rgb565[10:5],  rgb565[9:8]};
wire [7:0] b8 = {rgb565[4:0],   rgb565[2:0]};
wire [23:0] rgb888 = {r8, g8, b8};
```

- [ ] **Step 2：例化高斯（显示域）**

```verilog
parameter GAUSS_EN = 1;
wire        gauss_de;
wire [23:0] gauss_pix;
reg         flush_start_d;
always @(posedge pix_clk or negedge rst_n)
    if (!rst_n) flush_start_d <= 1'b0;
    else        flush_start_d <= de_reg && (y_act == 12'd587);
wire        flush_start = de_reg && (y_act == 12'd587) && !flush_start_d;
video_gauss3x3 #(
    .W(1024), .LINE_COUNT(576)
) u_gauss (
    .clk(pix_clk), .rst_n(rst_n), .frame_rst(vs_reg),
    .flush_start(flush_start & ~SCALE_BYPASS),
    .de_in(de_o), .pix_in(rgb888), .enable(gauss_en & ~SCALE_BYPASS),
    .de_out(gauss_de), .pix_out(gauss_pix)
);
```
`flush_start` 是 `pix_clk` 域单周期脉冲，必须接到滤波器的 `flush_start`；滤波器在 576 行输入结束后等待它再输出最后一行，否则会跨行错位。
面板输出改：
```verilog
de_r <= gauss_de;
r_r  <= gauss_de ? gauss_pix[23:16] : 8'd0;
g_r  <= gauss_de ? gauss_pix[15:8]  : 8'd0;
b_r  <= gauss_de ? gauss_pix[7:0]   : 8'd0;
```

- [ ] **Step 3：读窗口提前 1 行**

把阶段 2 的 `rd_en_win = de_reg && y_act>=12 && y_act<588` 改为：
```verilog
wire rd_en_win = de_reg && (y_act >= 12'd11) && (y_act < 12'd587);
```
framebuf `rd_en` 仍接 `rd_en_win`；面板 DE 现在来自 `gauss_de`（比输入晚 1 行 + 1 像素），黑边仍为 12/12。

- [ ] **Step 4：KEY1/LED1**

顶层端口加：
```verilog
input  wire key1,
output wire led1,
```
`constraints/cam2lcd2.fdc` 加（按硬件报告）：
```tcl
define_attribute {p:key1} {PAP_IO_DIRECTION} {INPUT}
define_attribute {p:key1} {PAP_IO_LOC} {C23}
define_attribute {p:key1} {PAP_IO_VCCIO} {3.3}
define_attribute {p:key1} {PAP_IO_STANDARD} {LVCMOS33}
define_attribute {p:led1} {PAP_IO_DIRECTION} {OUTPUT}
define_attribute {p:led1} {PAP_IO_LOC} {C19}
define_attribute {p:led1} {PAP_IO_VCCIO} {3.3}
define_attribute {p:led1} {PAP_IO_STANDARD} {LVCMOS33}
```
顶层消抖/切换（`pix_clk` 域）：
```verilog
reg [1:0] key_sync;
reg [19:0] key_cnt;
reg key_fired;
reg gauss_en = GAUSS_EN;
always @(posedge pix_clk or negedge rst_n) begin
    if (!rst_n) begin
        key_sync <= 2'b11; key_cnt <= 0; key_fired <= 0; gauss_en <= GAUSS_EN;
    end else begin
        key_sync <= {key_sync[0], key1};
        if (key_sync == 2'b10) begin // active-low press
            if (key_cnt != 20'hFFFFF)
                key_cnt <= key_cnt + 1;
            else if (!key_fired) begin
                key_fired <= 1'b1;
                gauss_en <= ~gauss_en;
            end
        end else begin
            key_cnt <= 0;
            key_fired <= 0;
        end
    end
end
assign led1 = gauss_en;
```
（若上板发现 KEY1 极性相反，改成 `2'b01`；消抖计数按 51.9MHz 约 20ms 调整。）

- [ ] **Step 5：`run_flow2.tcl` 加模块**

```tcl
add_design "$root/rtl/video_gauss3x3.v"
```

- [ ] **Step 6：仿真/构建**

```bash
cd scripts
iverilog -g2005 -o t_gauss.vvp tb_gauss3x3.v ../rtl/video_gauss3x3.v && vvp t_gauss.vvp
cd ..
/c/Pango/PDS_2025.2-ads/bin/pds_shell.exe -file scripts/run_flow2.tcl > run_gauss.log 2>&1
tail -1 run_gauss.log
grep -nE "stuck at constant|dangling|STA-3009|SDC-2030" run_gauss.log
```
Expected: 单测 PASS；构建 DONE；闸门干净。

- [ ] **Step 7：提交**

```bash
git add rtl/cam2lcd2_top.v rtl/video_gauss3x3.v constraints/cam2lcd2.fdc scripts/run_flow2.tcl
git commit -m "feat(video): add 3x3 Gaussian, KEY1 toggle, 16:9 letterbox alignment" -- rtl/cam2lcd2_top.v rtl/video_gauss3x3.v constraints/cam2lcd2.fdc scripts/run_flow2.tcl
```

---

### Task 12：降噪上板验证

- [ ] **Step 1：烧板（用户同意后）**

```bash
cmd //c flash.bat
```
Expected: `The done bit is 1`。

- [ ] **Step 2：判据**

- 暗场彩噪明显下降；
- KEY1 按下切换，LED1 状态同步；切换瞬间无 timing 跳变/撕裂；
- 文字/边缘可接受（3×3 高斯轻度平滑）；
- 上下黑边仍各 12 行；
- 遥测 `A/F≈2304`、`R/V≈2304`、`S=0`。

- [ ] **Step 3：记录并提交**

更新 `DELIVERY_REPORT.md`，提交。

---

## Phase 4：收尾与交付

### Task 13：最终回归 + 交付

- [ ] **Step 1：最终构建**

```bash
/c/Pango/PDS_2025.2-ads/bin/pds_shell.exe -file scripts/run_flow2.tcl > run_final.log 2>&1
tail -1 run_final.log
grep -nE "stuck at constant|dangling" run_final.log
grep -nE "STA-3009|SDC-2030" run_final.log
grep -nE "dev_map.*successfully" run_final.log
```
Expected: DONE；闸门干净；时序 MET。

- [ ] **Step 2：产品指纹**

```bash
md5sum proj2/prj_tasks/pnr_1/generate_bitstream/cam2lcd2_top.sbit
ls -l proj2/prj_tasks/pnr_1/generate_bitstream/cam2lcd2_top.sbit
```
记录到 `DELIVERY_REPORT.md`（与 fix31 的 `de2cb43d…` 不同是预期的）。

- [ ] **Step 3：最终上板回归**

场景：正常光、强光、暗场、室内、室外、网格/标记卡；记录：
- 强光色块、暗场色偏/彩噪；
- 全视野/比例/黑边；
- 降噪开关；
- 遥测各项；
- 连续运行 10 分钟无回卷/撕裂/死机。

- [ ] **Step 4：更新交付报告**

`DELIVERY_REPORT.md`：新增架构图、寄存器档位、缩放/降噪说明、遥测口径 `A/F=R/V=2304`、资源/时序、sbit md5、复现命令。

- [ ] **Step 5：提交**

```bash
git add DELIVERY_REPORT.md
git commit -m "docs: update delivery report for color/scale/denoise" -- DELIVERY_REPORT.md
```

---

### Task 14：单独提交 `flash.bat` 端口修复

- [ ] **Step 1：确认 diff 只有端口修复**

```bash
git diff -- flash.bat
```
Expected: 只新增 `-port 0` 与两条注释。

- [ ] **Step 2：提交**

```bash
git add flash.bat
git commit -m "fix(flash): let cdt_js pick a free port (65420 may be reserved)" -- flash.bat
```

---

## 验收清单（对照 spec）

- [ ] P1 降曝光使强光色块消失/缩小（若否，已走彩条隔离并有结论）。
- [ ] 最终曝光档位（P2 或 P3）在室内外均可用；暗场彩噪可接受；AWB 无明显偏色。
- [ ] 缩放在仿真中逐像素匹配黄金；全帧 `589,824` 像素、`576` 行。
- [ ] 上板全视野、比例正确、上下黑边各 12 行、无撕裂。
- [ ] 高斯冲激响应/黄金匹配；KEY1/LED1 工作；旁路无跳变。
- [ ] PnR 三闸门通过；资源记录（预计 LUT <10%、DRAM <10%）。
- [ ] `A/F=R/V=2304`（普通模式）；`SCALE_BYPASS=1` 时 `2880/2400`。
- [ ] 最终 sbit md5、构建日志、遥测日志、样张齐备；`DELIVERY_REPORT.md` 更新。
