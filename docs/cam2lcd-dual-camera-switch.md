# cam2lcd2 双目相机 KEY2 切换说明

- 日期：2026-10-27
- 工程：`D:\code\PDS\cam2lcd_200mini`
- 顶层：`rtl/cam2lcd2_top.v`
- 交付比特流：`deliver_h1x3/cam2lcd2_top_final.sbit`（md5 `5e40c231f903dd875e221f18349141fc`）

## 1. 功能概述

双目 OV5640 模块插在 J10。上电默认使用相机 0；按 **KEY2** 在相机 0 / 相机 1 之间切换，屏幕左上角的 32×32 色块和 LED2 指示当前相机：

| 指示 | 相机 0 | 相机 1 |
|---|---|---|
| 左上角角标 | 绿色 | 红色 |
| LED2（E18） | 灭 | 亮 |

- KEY0（C22）是**整板系统复位**，不是切换键；
- KEY1（C23）在当前版本未使用；
- 两颗镜头是并排的双目传感器，看同一场景，切换后画面会很相似；以角标颜色为准；
- 切换后画面会先黑约 0.5 秒再出现；上电会先黑约 1.5 秒。

## 2. 按键与引脚

按键映射以盘古 200mini 官方手册 §1.1.3.4.1 为准，并已用屏幕电平条实测确认：

| 信号 | 球号 | 说明 |
|---|---|---|
| KEY0 / sys_rst_n | C22 | 按低复位整板 |
| KEY1 | C23 | 当前未用 |
| KEY2 | B22 | 双目切换（本功能） |
| KEY3 | A22 | 未用 |
| KEY4 | B20 | 未用 |
| LED1 | C19 | 当前常亮（`led1 = 1`） |
| LED2 | E18 | 相机指示：亮=相机1 |
| heart_beat_led | C18 | DDR 初始化心跳 |

相机接口（J10）：

| 信号 | 相机 0 | 相机 1 |
|---|---|---|
| PCLK | L22 | M21 |
| DATA[0..7] | M24/R22/K26/K25/M25/N19/T24/R21 | M22/R23/T23/AB24/P26/M26/AA24/AB25 |
| HREF | T25 | U26 |
| VSYNC | L23 | U25 |
| SCL | P19 | AC24 |
| SDA | R20 | Y25 |
| RST | T22 | AC26 |

## 3. 设计结构

```
camera 0 (camera.v, 独立 SCCB/复位) ──┐
                                      ├─ negedge 采样寄存器（各自 PCLK）
camera 1 (camera.v, 独立 SCCB/复位) ──┘
                                      ↓ sel_cam 选择
                              cmos_8_16bit（pclk = 无毛刺 mux 输出）
                                      ↓
                     1024 列裁切 → fram_buf → DDR → LCD
```

### 3.1 两路初始化

- 例化两套 `camera.v`（`camera_inst0` / `camera_inst1`），各自驱动 `SCL_*/SDA_*/cam_rst_*`；
- 两套 `data_init` 在 `sys_clk` 下独立跑完 SCCB 配置（写-only，不依赖相机 PCLK）；
- `cam_init_done_0/1` 分别表示两路配置完成。

### 3.2 无毛刺像素时钟切换

`sel_cam` 先在 `camera_clk_0/1` 域各做 2FF 同步，再在各自时钟**下降沿**更新门控使能：

```verilog
en0 <= ~s0b;   // 在 camera_clk_0 下降沿
en1 <=  s1b;   // 在 camera_clk_1 下降沿
wire cam_clk_mux = (camera_clk_0 & en0) | (camera_clk_1 & en1);
```

`cam_clk_mux` 送 `cmos_8_16bit.pclk`，其内部再二分频出 `cam_pixel_clk`。约束文件里为 `u_cmos16/pixel_clk` 同时声明了两条 `create_generated_clock`（`cam_pixel_clk` / `cam_pixel_clk_1`，后者带 `-add`），PnR 对门控时钟给出 `SDC-2025` 提示（良性），时序仍 MET。

### 3.3 采集数据选择与切换复位

- 两路原始 DVP 数据分别在各自 PCLK 的下降沿采样（原来的抗采样点漂移做法）；
- `sel_cam` 选择 `cam_d_sel / cam_href_sel / cam_vs_sel` 进 `cmos_8_16bit`；
- `sel_cam` 变化时产生 `sw_rst`（约 1ms @27MHz），与所选相机的 `init_done` 一起门控 cmos 复位：

```verilog
wire cmos_rst_n = (sel_cam ? cam_init_done_1 : cam_init_done_0) & ~sw_rst;
```

`cmos_8_16bit` 复位后会等新相机的第一个 VS 上升沿再启动，避免从半行/半帧开始。

### 3.4 切换/上电黑屏过渡

切换后写侧帧地址与 DDR bank 需要几帧重新对齐；上电时 DDR 首帧内容与 AEC/AWB 也在收敛。用 26 位计数器 `pblank` 产生面板黑屏：

| 场景 | 计数值 | 时长 @27MHz |
|---|---|---|
| 上电（`rst_n` 释放后） | 40,000,000 | 约 1.48 s |
| `sel_cam` 变化 | 13,500,000 | 约 0.5 s |

`pblank` 经 2FF 同步到 `pix_clk`，在输出级把 `de_r` 拉低并强制 RGB=0。黑屏期间角标也隐藏。

### 3.5 KEY2 消抖

- `key2` 在 `sys_clk`（27MHz）下做 2FF 同步；
- **按电平持续计数**：同步后的电平为低就开始计数，连续约 19ms（19 位计数到 `19'h7FFFF`）才翻转 `sel_cam`；
- `k2_fired` 保证一次长按只翻转一次，松开后计数清零。

> 关键坑：早期版本只在 `k2_sync == 2'b10`（刚变低的那一拍）计数，下一拍电平变成 `2'b00` 就清零，计数器永远到不了阈值，按键完全无效。按键电平条能亮、但切换永远不触发，就是这个问题。

### 3.6 相机角标

输出级在 `de_o && x_act < 32 && y_act < 32` 时覆盖为：
- `sel_cam = 0`：绿色（R=0,G=255,B=0）
- `sel_cam = 1`：红色（R=255,G=0,B=0）

`x_act/y_act` 来自 `sync_vg`；角标用于在双目画面相似时确认当前相机，如不需要可在输出级删除这段覆盖。

## 4. 构建与烧写

```bat
C:\Pango\PDS_2025.2-ads\bin\pds_shell.exe -file scripts\run_flow2.tcl
flash.bat
```

- 默认产物：`proj2/prj_tasks/pnr_1/generate_bitstream/cam2lcd2_top.sbit`
- 交付留档：`deliver_h1x3/cam2lcd2_top_final.sbit`，md5 `5e40c231f903dd875e221f18349141fc`
- 时序：WNS +331 ps / TNS 0 / THS 0
- 资源：FF 7,228 (3%)、LUT 6,483 (5%)、DRAM 39、DRM 8 (2%)、IO 139 (35%)
- 传感器配置：P4 = 全自动 AEC、AGC 上限 1x；VTS 2448（约 14fps）、最大曝光 2432 行；自动 AWB
- 显示：fix31 裁切 1024×720，无缩放、无高斯（水平 1×3/5 抽头等替代版本在 `deliver_h1x3/` 备查）

## 5. 验证记录

1. **按键映射实测**：屏幕左上角显示 KEY1..KEY4 电平条，逐个按键确认「物理键 → 引脚/极性」，避免按丝印猜引脚（KEY0=C22 复位、KEY1=C23、KEY2=B22）。
2. **相机 1 单独验证**：把 `sel_cam` 上电初始值改为 1，画面正常，证明相机 1 的 SCCB/PCLK/数据链路可用。
3. **切换验证**：KEY2 切换后角标绿/红变化，双相机画面均正常；切换瞬态由 0.5s 黑屏掩盖。
4. 用户确认：“功能都调通了”。

## 6. 已知限制

- 双目画面相似，肉眼很难仅凭内容判断当前相机，需看角标/LED2；
- 切换有约 0.5s 黑屏，上电有约 1.5s 黑屏；
- 未实现缩放与 3×3/垂直降噪（行缓存/整行延迟通路在推断 LUTRAM、厂商 SDPRAM IP、纯 FF 移位寄存器三种实现下均黑/白屏，需片上 ILA 继续定位）；
- KEY1 当前空闲；如需第二功能可在 `key1` 上加同样的电平消抖。
