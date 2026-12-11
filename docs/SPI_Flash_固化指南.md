# SPI Flash 固化指南（cam2lcd_200mini / 盘古 676 200K MINI）

> 首次落地：2026-10-25。目标：把 `.sbit` 写进板上 SPI Flash，掉电后自动加载。
> 与 `flash.bat` 的区别：`flash.bat` 只做 `cfg_program`（下载到 SRAM，掉电丢失）；本指南做的是**固化**。

## 0. 结论

- 一键固化：`flash_spi.bat`（默认烧 `deliver_fix31/cam2lcd2_top.sbit`）
- 只检查不写：`flash_spi.bat --scan`
- 成功判据：擦/写/校验后**回读**，`fc /b` 与写入镜像逐字节相同
- 首次固化后上电加载约 **25 s 量级**，原因见 §6

## 1. 板载 Flash（实测，不是 Winbond）

| 项 | 值 |
|---|---|
| 型号 | **XTX XT25BF128**（板子 BOM 与 W25Q128JV 二选一） |
| JEDEC ID | `0x0B4018` |
| 容量 | 128 Mb = 16 MB |
| 访问方式 | JTAG 间接（经 FPGA 的配置 SPI 口），链上只扫到一个配置 Flash |
| 共享 | 板上两片 Flash 共享 `SPI_CLK`（H13），JTAG 桥访问的是配置口那一片 |

⚠️ 不要按 `W25Q128`（`0xEF4018`）处理：ID 不同，PDS 表里必须补 XTX 条目。

## 2. PDS Flash 表补丁（PDS 重装后必须重做）

**症状**（未打补丁时）：

```
E: JtagServer-0336: The Flash ID detected is 0xb4018 ...
   this flash type is not supported.
E: Configuration-0008: Failed to execute the command 'Scan Outer SPI Flash'.
```

**原因**：PDS 2025.2 的 `arch/vendor/pango/arch/cdt/flash_list_cd.cfl` 没有 XTX（厂商 ID `0x0B`）条目。降 Cable 频率无效（1 MHz 与默认档都复现）。

**修复**：

```bat
cmd /c scripts\patch_pds_flash_table.bat
```

脚本幂等（已打补丁则直接返回），作用：

- 备份原文件为同目录 `flash_list_cd.cfl.orig_bak`（仅首次）
- 在 `WINBOND/W25Q` 组内、`W25Q128Q` 之后插入：

```
["XT25BF128", "0x000B4018", "0x8000000", ["3000","700","2000","150","200000","40000","false"],
 ["SPI X1, 24-bit address","SPI X2, 24-bit address","SPI X4, 24-bit address"], false]
```

（时序/容量照抄 `W25Q128Q`；这颗是它的兼容替代。）

**回退**：把 `flash_list_cd.cfl.orig_bak` 覆盖回去。项目内也留了一份
`flash_out/flash_list_cd.cfl.bak`。

## 3. 一键脚本 `flash_spi.bat`

```bat
rem 默认：deliver_fix31/cam2lcd2_top.sbit
flash_spi.bat

rem 指定任意 sbit
flash_spi.bat deliver_h1x3\cam2lcd2_top_p4_nogauss.sbit

rem 只生成 sfc + 扫链/扫 Flash，不写 Flash（干跑）
flash_spi.bat --scan
```

流程（5 步）：

1. `cfg_gen_sfc`：sbit → sfc（`-device_name XT25BF128 -sbit_start_address 0`）
2. 起 `cdt_js.exe -port 51234` 并等 `use port`
3. `cfg_connect → cfg_set_cable_property 1MHz → cfg_scan_chain → cfg_jtag_flash_scan_device
   → assign_file → erase → program → verify`
4. `cfg_jtag_flash_readback` 回读
5. `fc /b` 比对回读与写入镜像；不一致即失败

产物与日志统一在 `flash_out/`：`gen_sfc.log`、`program.log`、`readback.log`、
`readback.diff`、`cam2lcd2_spi_flash.sfc`、`readback\cam2lcd2_spi_flash_rb.sfc`。

注意：

- 脚本会 `taskkill /F /IM cdt_js.exe`，别和别的会话同时用同一个下载器。
- 固定 1 MHz 是为了稳定性；整轮约 5.5 分钟。
- 退出码 0 = 成功；非 0 = 失败（看 `flash_out` 对应日志）。

## 4. 手动流程（与脚本等价）

```tcl
# 1) sbit -> sfc
cfg_gen_sfc -sbit D:/.../x.sbit -sfc D:/.../x.sfc \
            -device_name XT25BF128 -sbit_start_address 0

# 2) 固化
cfg_connect -ip 127.0.0.1 -port 51234
cfg_set_cable_property -index 0 -freq 1MHz
cfg_scan_chain
cfg_jtag_flash_scan_device -device_index 0
cfg_jtag_flash_assign_file -file D:/.../x.sfc -device_index 0
cfg_jtag_flash_erase -device_index 0
cfg_jtag_flash_program -device_index 0
cfg_jtag_flash_verify -device_index 0
cfg_disconnect
```

- `sfc` 与 `sbit` 在 X1 / 24-bit / 起始地址 0 下**逐字节相同**，这是正常现象，不是转换失败。
- `erase` 默认模式（auto/整片）实测 29 s。

## 5. 校验判据

- **主判据**：`cfg_jtag_flash_readback` 后与输入镜像 `cmp`/`fc /b` 逐字节相同。
- 回读前必须先 `cfg_jtag_flash_assign_file`，否则报
  `Configuration-0016: Flash device has no bitstream file`。
- `cfg_jtag_flash_verify_checksum` 需要 `.scs` 旁文件（生成 sfc 时 `-write_checksum TRUE` 才有），
  否则报 `Cannot open file *.scs`；**与烧写成败无关**，脚本不使用它。
- 工具自身的 `cfg_jtag_flash_verify` 只是第一道，不能替代回读比对。

## 6. 启动加载时间（为什么"很久"）

当前 fix31 位流设置（`proj2/.../generate_bitstream/report_db/generate_bit_stream_settings.db`）：

| 设置 | 值 |
|---|---|
| Compress Bitstream | `false` |
| Optimize Compress | `false` |
| Master Configuration Clock Frequency | `2.99M`（Logos2 默认） |
| 镜像大小 | 9,188,552 B |

理论加载时间 ≈ 9,188,552 × 8 ÷ 2.99 MHz ≈ **24.6 s**，与实测"很久"一致。

提速杠杆（任选，均需重新生成位流并上板验证）：

1. **压缩位流**：Generate Bitstream → Create Bit File 里勾 `Compress Bitstream`
   （可同时勾 `Optimize Compress`）。镜像变小，加载变快；注意动态重配场景官方不建议压缩。
2. **提高主配置时钟**：`Master Configuration Clock Frequency` 当前是 2.99M，可在位流设置里选更高档
   （具体档位见 GUI 下拉）；SPI Flash 与信号完整性要能跟上。
3. **x8 / 双片模式**：本板两片 Flash 共享时钟；若改用 x8 启动，带宽翻倍，但生成/烧写流程不同（见 §7）。

> 压缩会改变 sbit 的 md5，交付指纹要同步更新；功能是否等价需重新上板验收。

## 7. 失败与恢复

| 现象 | 处理 |
|---|---|
| 上电后不启动 / 黑屏 | 先用 `flash.bat` 烧 SRAM 确认链路与画面；再查启动模式（M[2:0] 电阻）与是否 x8 双片启动 |
| 怀疑 x8 双片 | GUI Fabric Configuration → 右键 FPGA → "operate outer flash through fpga" → 勾 `SPI X8`，给两个 sfc；Tcl 的 `cfg_jtag_flash_*` 只接受单个 sfc |
| 扫不到 FPGA | 查供电/排线/驱动；`cfg_set_cable_property` 降频；`tasklist | findstr cdt_js` 清残留 |
| 扫到 FPGA 但 Flash ID 报不支持 | PDS 表被打回原版（重装/升级）⇒ 重跑 `scripts\patch_pds_flash_table.bat` |
| 回读不一致 | 降频到 500 KHz 重烧；仍不一致则查 Flash 焊接/供电 |

## 8. 变更记录

- **2026-10-25 首次固化**：镜像 `deliver_fix31/cam2lcd2_top.sbit`
  （md5 `de2cb43d31c995c65c4e57d95526b078`，9,188,552 B）。1 MHz 下擦 29 s / 写 220 s /
  工具校验 76 s / 回读 76 s；回读比对逐字节一致。断电重上电成功，加载约 25 s 量级。
- 备注：项目 §8.1b 记录的当前默认是 `deliver_h1x3/cam2lcd2_top_p4_nogauss.sbit`
  （md5 `5df46d6b1944c611f429d14568522ed2`）。本次按用户指定固化的是 fix31；
  要换版本直接 `flash_spi.bat deliver_h1x3\cam2lcd2_top_p4_nogauss.sbit`。
