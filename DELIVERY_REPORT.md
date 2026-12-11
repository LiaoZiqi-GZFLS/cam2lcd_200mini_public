# cam2lcd_200mini 交付报告（cam2lcd2）

**日期**：2026-10-04　**状态**：①~⑪ 全部根因板上闭环，双挂账结清，画面验收"正常"
**目标读者**：需要集成/复现/维护本工程的工程师

> 注：本目录 `README.md` 描述的是 v1 首版（双目+平坦流），已过时；**当前交付 = cam2lcd2（教程家族 fram_buf 管线）**，以本报告为准。

---

## 1. 交付物清单

| 文件 | 说明 |
|---|---|
| `deliver_fix31/cam2lcd2_top.sbit` | **最终比特流**（9,188,552 B，md5 `de2cb43d31c995c65c4e57d95526b078`）。PG2L200H/FBB676/-6，PDS 2025.2 生成 |
| `flash.bat` | 一键烧录（默认烧 proj2 sbit；**缺产物即报错，绝不静默回退**）；JTAG 自报端口轮询、done bit 判据 |
| `flash_spi.bat` | **SPI Flash 固化**（掉电保存）：sbit→sfc→erase/program/verify→回读逐字节比对；默认 1 MHz、约 5.5 min。用法见 [docs/SPI_Flash_固化指南.md](docs/SPI_Flash_固化指南.md) |
| `scripts/patch_pds_flash_table.{bat,ps1}` | PDS 重装后补 XTX XT25BF128 表项（幂等、带备份） |
| `rtl/` | 全部 RTL（厂家复制件 + 本项目改动，改动点见 §4） |
| `constraints/cam2lcd2.fdc` `constraints/ddr_200H.fdc` | 主约束（时钟/异步组/引脚）+ DDR IP 约束（**fdc 有顺序要求，见 §7**） |
| `ip/` | wr/rd_fram_buf 行缓存 IP（idf+rtl）、DDR_200H IP（均厂家原样） |
| `scripts/run_flow2.tcl` | 一键全流程：compile→synthesize→dev_map→pnr→bitstream（**-gplace_seed 1**） |
| `scripts/tb_*.v` `scripts/stub_rambuf*.v` | 仿真装置族（iverilog 可跑，见 §6） |
| `run_fix31.log` | 最终构建日志（三闸门审查依据） |
| `deliver_fix30/` | 历史存档：曝光合规前版本（md5 `9ba11890…`），仅留档 |
| `log/` `logs/` | PDS 工具日志、JTAG 日志 |

**烧录**：`cmd //c flash.bat`（残留 cdt_js 占用时先 `taskkill /F /IM cdt_js.exe`，正常耗时 ~8s）。
**产物验收指纹**：同 seed 下 PnR Checksum 会重复（布局确定性），**判断"是否真的重新生成"必须比 sbit 的 md5**。

---

## 2. 系统架构（cam2lcd2）

```
OV5640 (J10 CAM0, 1280×720 RGB565, 厂家 data_init 254 条表 SCCB 初始化)
   │  camera_clk_0 引脚捕获：negedge 采样（数据眼正中，见 §4-⑧）
   ▼
cmos_8_16bit ── 8bit→16bit 拼对（每行空白期重锚相位）+ ÷2 pixel_clk + 整行 de_o 包络
   │  写侧裁列：col_cnt<1024 门控（家族契约 H_NUM==显示宽度，天生不支持宽裁，必须写侧裁）
   ▼
fram_buf (H_NUM=1024, V_NUM=720)        ← 教程家族双缓冲行结构引擎
   │  wr_buf：整行连续包络排空 + 短行原子回滚 + 读写 bank 分离
   │  AXI 直连 DDR_200H（core_clk 125MHz）
   ▼
sync_vg 1024×600 @51.923MHz → rd_buf 窗口读（读写者反 bank，永不撞）
   ▼
寄存器级 RGB565→888 → LCD 脚（J26，HS/VS 反相、pclk 反相沿、PWM 常亮）

帧同步：frame_sof = 行包络持续拉低 ≥1.16ms（消隐间隙判帧尾，绕开噪声 vsync 脚）
遥测：cam_dbg → uart_tx → 板载 CP2102 (COM7, 115200)
```

- 相机 15.7fps / 显示 60.8Hz；pix_clk 由 `pll_80m` GPLL 产出（**DUTYx==RATIOx 铁约定**，详见记忆 pds-gpll-static-params）。
- 拓扑参数（顶层）：`TEST_PATTERN=0` `TEST2=0` `MARKER_TEST=0`（诊断开关，交付态全关）。

---

## 3. 引脚与板卡

- **板**：盘古 200K-MINI（PG2L200H + MES-PG2L676-Mini），VADJ=3.3V 固定。
- **屏 = J26（左下）**、**相机 = J10（上面，CAM0）**、DDR3 = R4/R5 球组；sys_clk=D18、rst_in=C22。
- 引脚全部来自官方 .fdc 逐格核对 + 上板实测（见 `hwtest-200mini` 报告与项目记忆 hwtest-200mini-pinmap）。
- **接线注意**：杜邦线飞线会引入固定列位的数据错误与偏色——**直插**（用户实测定案）。

---

## 4. 相对厂家基线的 RTL 改动（集成者必读）

厂家来源：`OV5640双目摄像头资料/实验例程3-基于200K-MINI PG2L200H-676/`（rtl + IP 复制，**原仓库零改动**）。
以下按"文件 → 改动 → 对应根因"列出；**每条改动都有板上/仿真证据，勿当成冗余清理掉**：

| # | 文件 | 改动 | 根因（证据） |
|---|---|---|---|
| ① | `rtl/tutorial/cmos_8_16bit.v`（接整流级） | 整流级接入替代 camera_data.v 的隔拍 strobe | wr_buf 要连续包络、wf_wr_en 是隔拍脉冲 ⇒ x_cnt 振荡零排空黑屏（tb_wr_buf A/B 80/80） |
| ② | `rtl/cam2lcd2_top.v` DDR 实例 | 补全 34 个 debug 端口 tie（dbg_ddrphy_rst_n=1'b1 等） | 漏端口 ⇒ PHY 永久复位 ⇒ ddr_init_done≡0 ⇒ 写链常量折叠黑屏（三闸门拦下） |
| ③ | `rtl/cam2lcd2_top.v` 写侧裁列 | `col_cnt<1024` 门控 cam_de1024 | 教程家族 H_NUM 必须==显示宽度，读侧无法裁 ⇒ 每行 +128 字漂移满屏花 |
| ④ | `rtl/tutorial/rd_buf.v` + `fram_buf.v` | rd_buf 新增 `wr_bank` 输入，接 `~wr_frame_cnt[0]` | 双计数器独立翻 bank ⇒ 半时间撞同 bank 撕裂（1bit 改道） |
| ⑤ | `rtl/cam2lcd2_top.v` | `frame_sof`：行计数 720 沿（后升级为消隐判帧尾，见⑪）替代 vsync 脚 | vsync 引脚 ~70 假沿/秒 ⇒ wr_rst 乱触发 |
| ⑥ | `rtl/pll_80m.v` | `STATIC_DUTY1 104→26`（DUTYx==RATIOx） | DUTY1=4×RATIO ⇒ pix 实测 8.77MHz、屏 10.3Hz；修后 51.93MHz/60.8Hz（板上量频判据） |
| ⑦ | `rtl/tutorial/wr_buf.v` | 排空触发改**精确整行** `x_cnt>=H_NUM`；短行**原子回滚** `wr_addr<=line_base`；遥测加 S 计数 | 短行半排空 ⇒ 半新半旧行错位+帧内横移（tb_wr_rollback PASS；上板 S=0 保留为防线） |
| ⑧ | `rtl/tutorial/cmos_8_16bit.v` | cnt 字节配对**每行空白期重锚**（`else cnt<=0`）；三输入寄存器 posedge→**negedge** 采样 | rst_n 中途释放锁死错相位+同沿 race（tb_cmos_align 双向：修 PASS5/5 原版 FAIL3/5） |
| ⑨ | （硬件） | 相机接线杜邦线→**直插** | 固定列位花斑/偏色主源（用户对照实测） |
| ⑩ | `rtl/tutorial/wr_buf.v` | **保持厂家原版 line_flag=0 记账**（曾改为 1 引入 16px 边缘回卷，已回退） | 厂家 "+1 残留" 是同步 RAM 首拍 `rd_wdata_1d` 桥的补偿，**改前先推 data 流**；反例已归档 |
| ⑪ | `rtl/cam2lcd2_top.v` | `frame_sof` = 行包络持续低 `BLANK_TH=60000` pixel_clk（≈1.16ms）判帧尾（**替代**720 计数） | 计数制把开机相位差锁死（帧尾写进 buffer 头=顶部回卷带）+ 与第720行排空竞争（读窗相位按帧翻转=左右闪）。消隐判据裕量 14×+，sof 永远落在排空之后且相位自对齐 |
| + | `rtl/camera/data_init.v` | `REG_NUM 248→254` 追加手动曝光/增益：`3503=07`、`3500/01/02=00/4C/00`（=**1216 行 < VTS 1224 合规**，手册 p50 单位 line×16）、`350A/B=00/10`（1× 增益） | 关自动增益：暗场 AGC 拉满放大暗电流成彩噪闪烁 |
| + | `rtl/cam_dbg.v` + `rtl/uart_tx.v` | 每 tick UART 遥测（uart_tx 复制自 hwtest，sha 核） | 上板判据通道（§5） |
| + | `constraints/cam2lcd2.fdc` | `create_generated_clock cam_pixel_clk`（÷2，须排在 create_clock 后）+ uart_txd C24 LVCMOS33 | 时钟关系缺失会被静默丢弃 |

**未改动的原版**：`wr_buf` 的 rd_addr 记账/line_flag（⑩教训）、`rd_ctrl/wr_ctrl/wr_cmd_trans`、DDR_200H 全套 IP、sync_vg、相机 SCCB 时序（camera.v/SCCB.v）。

---

## 5. 运行时遥测（集成联调必备）

- 物理口：**板载 CP2102 = COM7，115200-8N1**（FTDI 0403:6010 是下载器口，不是它）。
- 每 **0.268s**（tick=2^25 core@125MHz）一帧 ASCII，97 字符，行首 `I=`：
  `I= I SCCB完成 | X= pix_clk周期/tick(→频率) | pL= 行周期 | L= 包络行数 | H= 原始href沿数 | F= 帧数 | pF= 帧间隔 | V= 显示帧 | S= 短行数 | G= pclk最长空洞 | A= AXI写突发 | R= AXI读突发 | P= pclk计数 | T/U= href周期/高宽`
- **健康判比**（与频率无关）：`I=1`、`A/F≈2880`（720行×4突发）、`R/V≈2400`、`V/F≈2`、`S=0`、`G` 每 tick 刷新（pclk 活）。
- **画面定格三元组**：`I=1 且 G>0 但 H=0 L=0 F=0 A=0` ⇒ 相机物理层（断电重启/重插排线），**不是逻辑问题，别急着烧新版**。

---

## 6. 构建与仿真

```bash
# 全流程（约 6 分钟，产物 proj2/prj_tasks/pnr_1/generate_bitstream/cam2lcd2_top.sbit）
/c/Pango/PDS_2025.2-ads/bin/pds_shell.exe -file scripts/run_flow2.tcl > run.log 2>&1
```

**烧板前三闸门（每版必过，缺一不烧）**：
1. 折叠审查：日志无新增 `stuck at constant`/`dangling`（良性白名单：计数器高位超量程、ASCII bit7、`rd_cnt` 步长低位、`blank_cnt[16]` 等步长数学类）；
2. 无 `STA-3009`/`SDC-2030`（时钟引用在 create_clock 之后）；
3. `dev_map ... successfully`（0 error）。
外加：`after hold fix` 的 **TNS/WNS/THS/WHS ≥ 0**（本交付：TNS=0 / WNS=+13 / THS=0 / WHS=40；WNS 厚度随 seed 摆动，判符号）。

**仿真（iverilog，无需 PDS）**：
```bash
cd scripts
iverilog -g2005 -o t.vvp tb_wr_buf.v      ../rtl/tutorial/wr_buf.v stub_rambuf.v && vvp t.vvp   # 包络契约 A/B
iverilog -g2005 -o t.vvp tb_wr_rollback.v ../rtl/tutorial/wr_buf.v stub_rambuf.v && vvp t.vvp   # 短行回滚
iverilog -g2005 -o t.vvp tb_cmos_chain.v  ../rtl/tutorial/cmos_8_16bit.v ../rtl/tutorial/wr_buf.v stub_rambuf.v && vvp t.vvp
iverilog -g2005 -o t.vvp tb_cmos_align.v  ../rtl/tutorial/cmos_8_16bit.v && vvp t.vvp           # 字节相位双向判据
iverilog -g2005 -o t.vvp tb_wb_phase.v    ../rtl/tutorial/wr_buf.v stub_rambuf_sync.v           # 环取指内容（见下）
```
> **tb 警示（黑盒装置三坑）**：mock DDR 起拍延迟≠真 wr_cmd_trans 握手（1 拍 vs ≥8 拍）；跨帧共享 shadow 会被覆写（预期须在写行时刻入队）；激励必须 `#1` 错开时钟边沿。**tb 与板不一致时，以板上单变量 A/B 为准。**

---

## 7. 约束/移植注意事项

- **fdc 是顺序执行的**：引用时钟的约束必须排在 `create_clock` 之后，否则 `get_clocks` 空集、**静默丢弃**（用 `device_map_timing_constraint.db` 自查）。
- `run_flow2.tcl` 会**先删 proj2 再编译**——构建失败会销毁上份好 sbit；`flash.bat` 已 fail-loud。
- `-gplace_seed`：时序踩线时换 seed 重跑（seed0 曾 WNS=-3 被闸门拦，seed1 过）。
- 新增/更换厂家时钟 IP 必须自补 `create_clock` + `set_clock_groups -asynchronous`（v1 首版的教训）。
- 换分辨率：读写两侧 `H_NUM/V_NUM` 同参派生自动对齐；**宽度必须写侧裁**（读侧无法裁）。

---

## 8. 已知状态与观察项

| 项 | 状态 |
|---|---|
| 画面 | 实时、无回卷、无花/抖（fix29 边缘四条验收 + fix30/31 收官"画面正常"） |
| 色彩 | 直插后基本正常；AWB=auto（0x3406 未写）。**复发偏蓝的两条路**：手动 AWB（0x3406=1 + 0x3400-05 增益）或调 0x519x 阈值 |
| 曝光 | 已合规（1216 行 < VTS 1224，fix31 验收亮度不变 ⇒ 原先硅片钳位） |
| 传感器配置 | 手动 AEC/AGC（防暗场 AGC 噪声）；彩条/渐变诊断位 `0x503D` 已回 00 |
| 遥测 T 双模 {4900,9900} pclk | 测量现象级谜题，多探针互证不损像素内容，不阻塞 |
| 诊断工具 | `MARKER_TEST`（左红/右绿/顶品红/底青标记尺）、`TEST_PATTERN`/`TEST2` 注入、`0x503D` 传感器彩条——均为定位利器，交付态全关 |


## 8.1 2026-10-20 增量：裁切 + 水平 1x3 高斯（已上板）

- **交付比特流**：`deliver_h1x3/cam2lcd2_top.sbit`，md5 `61b015341f8167d17bf15a9004c7a5cb`。
- **顶层**：fix31 的相机/裁切/读窗口保持不变；显示前加水平 `[1 2 1]/4` 高斯（RGB565→RGB888 显式位复制），只用像素历史寄存器，无 RAM、无 Verilog 函数，约 2 像素延迟。KEY1/LED1 引脚保留，LED1 常亮。
- **资源/时序**：LUT 6221 (4%)、FF 7111 (3%)、DRAM 39、DRM 8；WNS +60 ps / TNS 0 / THS 0 / WHS +40。
- **上板**：用户确认“画面正常”。
- **3x3 行缓存路线暂停**：推断式 1024x16 LUTRAM、1024x24、拆分 12+12、函数→显式组合、旁路→滤波，全部板上黑屏；RTL/黄金/1024 宽冲激仿真全绿。已确认 PDS 分布式 RAM 的**总位宽上限为 16**，函数内联不可靠，且行缓存读回在硬件上不可用。后续如需真 3x3，改用厂商 `ipm2l_sdpram` IP（同步读 + 1 拍流水）。
- **缩放未交付**：5:4 双线性（PDS 把 lb0/lb1 合并成带 byte-write-enable 的 BRAM）与最近邻（单 2Kx16 SDPRAM）板上均未通过；当前仍是 1024x720 裁切。

### 8.1a 2026-10-20 垂直 3x1 / 完整 3x3 尝试（未通过，已放弃）

- 用厂商 `ipm2l_sdpram_v1_10_rd_fram_buf` 显式 BRAM IP 做了 3 个 1024x24 行缓存（同步读、1 拍流水），接在水平 1x3 后做垂直 3x1；单元测试 V3 PASS，PnR WNS +43 ps，但板上**白屏**。
- 再试“读窗口保持 fix31 原样 600 行、垂直模块丢最后一行、不用 flush”：WNS +57 ps，板上仍**黑屏/白屏**。
- 结论：问题不在 RAM 推断方式（推断 LUTRAM 与显式 BRAM IP 都失败），而在“1 行延迟 + 行缓存读回”这一整条通路；继续盲试无价值，已回退为只交付水平 1x3。
- 实验源码/测试留档：`logs/exp_v3/`（line_ram_1024x24.v、video_gauss3x1.v、line_ram_sim.v、tb_gauss3x1.v）。
- 最终交付：P4（AEC 自动 + AGC 上限 1x）+ 水平 1x3，`deliver_h1x3/cam2lcd2_top_p4_agc1x.sbit`（md5 `d7e3625a485f6c8765bd85731e2489db`，WNS +60 ps）。

### 8.1b 2026-10-20 纯 FF 行延迟版 3x3（也未通过）与最终交付

- 用两路 1024×24 纯 FF 移位寄存器做垂直行延迟，不经过 RAM；单元测试 VSR PASS，PnR 资源为 FF 56,301（18%）、LUT 4%，WNS +123 ps，但板上仍然黑屏/白屏。
- 因此故障不在 RAM 推断或地址选择，而在“整行延迟后送屏”这一整条路径；继续推进需要片上 ILA 或信号探针。
- 最终默认交付为 fix31 裁切 + P4（AEC 自动、AGC 上限 1x）、无高斯：`deliver_h1x3/cam2lcd2_top_p4_nogauss.sbit`，md5 `5df46d6b1944c611f429d14568522ed2`，WNS +25 ps；用户确认当版画面正常。水平 1x3 版本则保留为 `cam2lcd2_top_p4_agc1x.sbit`。

## 8.2 2026-10-27 最终交付：双目 KEY2 切换 + P4/15fps

- **比特流**：`deliver_h1x3/cam2lcd2_top_final.sbit`，md5 `5e40c231f903dd875e221f18349141fc`，WNS +331 ps / TNS 0 / THS 0；资源 FF 7,228 (3%)、LUT 6,483 (5%)、DRAM 39、DRM 8 (2%)、IO 139 (35%)。
- **通路**：fix31 裁切 1024x720 + P4（全自动 AEC、AGC 上限 1x）+ VTS 2448（约 14 fps）+ 最大曝光 2432 行 + 自动 AWB；**无高斯**。
- **双目切换**：相机 0/1 各一套 `camera.v`（独立 SCCB/复位）；无毛刺 pixel-clock 二选一（使能只在各自时钟下降沿变化）+ 切换时 cmos 采集复位；KEY2（B22）切换，LED2（E18）与屏幕左上 32x32 角标（绿=相机0，红=相机1）指示；KEY0（C22）是整板复位，KEY1（C23）未用。
- **消抖修复**：原逻辑只在 `k2_sync == 2'b10` 的边沿拍计数，下一拍电平变 `2'b00` 就清零，永远到不了阈值；改为“同步后电平为低就持续计数”。
- **切换过渡**：上电黑屏约 1.5 s、切换黑屏约 0.5 s，盖住 DDR 首帧/帧地址与 bank 重对齐、AEC/AWB 收敛的瞬态；用户确认“功能都调通了”，切换后的偶发花屏由这段黑屏掩盖。
- **诊断方法留档**：先用屏幕电平条把“物理按键 -> 引脚/极性”钉死（KEY0=C22 复位、KEY1=C23、KEY2=B22），再改消抖；避免继续按丝印猜引脚。
- **未交付**：缩放；3x3/垂直降噪（行缓存/整行延迟通路在推断 LUTRAM、厂商 SDPRAM IP、纯 FF 移位寄存器三种实现下均黑/白屏，需片上 ILA 再查）。
---

## 9. 关键根因索引（复盘/回归对照用）

黑屏→花屏→彩条闪→抖动→花抖→回卷，逐层收敛：
1. wr_buf 包络契约（隔拍脉冲 vs 连续包络）　2. DDR 漏端口常量折叠　3. 宽度裁剪行漂移
4. 双 bank 撞车　5. vsync 脚噪声（→行计数 SOF）　6. PLL DUTY1（8.77MHz 假帧率）
7. 短行排空失步（防线保留）　8. cmos 字节配对相位/同沿采样　9. 杜邦线接触
10. （反例）line_flag 改动破坏厂家首拍补偿　11. sof 计数相位锁死 + 帧边界排空竞争（→消隐判帧尾）

详细过程与证伪清单：项目记忆 `cam2lcd-camera-to-lcd.md`。

---

## 10. SPI Flash 固化（2026-10-25 新增）

- 板载配置 Flash 实测为 **XTX XT25BF128**（JEDEC `0x0B4018`），PDS 2025.2 表内无 XTX，需先跑 `scripts\patch_pds_flash_table.bat`（PDS 重装/升级后要重做）。
- 固化：`flash_spi.bat`（默认 fix31）或 `flash_spi.bat --scan` 干跑；判据 = 回读与写入镜像 `fc /b` 逐字节一致。
- 实测（1 MHz）：擦 29 s / 写 220 s / 工具校验 76 s / 回读 76 s；断电重上电成功，加载约 **25 s**。
- 加载慢的原因：位流未压缩（9,188,552 B）+ 主配置时钟 `2.99M`（Logos2 默认），理论 ≈24.6 s。提速可选 `Compress Bitstream` / `Optimize Compress`、提高 `Master Configuration Clock Frequency`、或 x8 双片；均需重新生成并上板验收（压缩会改变 sbit md5）。
- 本次按用户指定固化 fix31（`de2cb43d…`）；§8.1b 的最新默认 `deliver_h1x3/cam2lcd2_top_p4_nogauss.sbit`（`5df46d6b…`）可直接换路径烧。
- 完整步骤、判据、失败恢复见 [docs/SPI_Flash_固化指南.md](docs/SPI_Flash_固化指南.md)。
