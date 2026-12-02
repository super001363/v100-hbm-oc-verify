# 自定义 ROM（SM 解锁线）与改法（2026-11-30；2026-12-02 增补 v4/v5）

Tesla V100-PCIe-32GB（10de:1db6，VBIOS 88.00.7E）的 FWSECLIC InfoROM 溢出实验 ROM。
本目录 ROM 均为 1 MiB 全片（0x000000..0xFFFFF），可直接整片烧录/回滚；`diff_*.hex` 是逐 byte 差异，可独立复核。

## 文件

| 文件 | sha256 | 说明 |
|---|---|---|
| stock_1db6_20261130_fullchip.bin | c1d9ab33649c99c9c29483c45303abf877fa3007500c6ffa274805f6848971dd | 原厂 ROM，烧录前 CH341A 读片备份 |
| custom_b_82sm_20261130_fullchip.bin | 16ae64e6e9c04f3efd46af3c7ba5fdb80ac782a2953a76ae591af9cff9ce9359 | B 版（82SM 方案）＝ stock + 79 bytes |
| custom_a_84sm_20261130_fullchip.bin | 615bc06dcf0e6bab90604b646f1991f743ca2d03f0482c14bd61cde1d1a231db | A 版（84SM 方案）＝ stock + 79 bytes（与 B 差 4 bytes） |
| custom_v4_20261202_fullchip.bin | 79143a61df31cc50e2ac216d8967fd77bb4d75189606091a876f6c41600c76cb | v4（84SM 候选，已被 v5 取代的中间版）＝ stock + 79 bytes |
| custom_v5_82sm_20261202_fullchip.bin | 2485fa3336870f4c4618b02a6fa246c42bd5e1273d692fc1f4ebf9ee0bc4f82d | **v5（现役候选，待测）** ＝ stock + 79 bytes（与 v4 差 7 bytes） |

stock 的内容区 = 338,432 B（0x000000..0x529FF），1 MiB chip 其余全 FF（已验证）；
RMA/事件 log 区 0x43004..0x4C019 是运行期可变的，不同时间读片该段不同属正常。

## 机制（FWSECLIC InfoROM 溢出）

GV100 的 vBIOS 内含一份签名的 FWSECLIC（Falcon）ucode。其函数 `0x607E` 把一个 InfoROM
对象**自声明的 U16 size** 从 ROM 拷进固定 DMEM 缓冲 `0x49D9`，不做长度检查。把该对象
（ULF，经 InfoROM 对象链走查定位，本卡 aperture 0x05162D ＝ 物理 0x05202D，aperture 偏移比
物理地址低 0xA00）的声明 size 扩大，拷贝就会越过缓冲、打到 `0x607E` 自己的返回地址槽，
把执行流引到**签名映像内部**的 PRI 写 gadget：

```
0x607E 尾声   mpopaddret $r4 0x8c    ; r0..r4、$pc 全来自我们的栈
0x22C5        mov b32 $r10 $r1       ; r10 = 地址
0x22C7        mov b32 $r11 $r0       ; r11 = 值
0x22C9        lcall 0x2294           ; 直写 BAR0: D[0x14000000 | addr] = value
0x22CD        mpopret $r1            ; 下一笔 (值,地址) + 下一个 $pc（每笔 12 字节）
```

第一笔写走 `mpopaddret` 保存寄存器；其余每笔一个 12 字节链节；最后一节指向 **resume
gadget**（本卡用 0x49BD `mpopret $r6`，pop 0x1C，正好容纳 4 笔），恢复原始启动流——
启动照常继续，写是 RAM 级的（冷开机复原）。

构建工具 `build_payload.py`（duggasco/CMP100-210，本包 `hbm_mclk_switch.py` 同源仓库）带
**构建门禁**：逐 gadget 字节签名 + IMEM sha256 + 栈 canary 全核对，FWSECLIC 构建对不上直接
拒建（本卡 IMEM sha256 前 16 位 `9e5999d78b0fd81b`；stock V100 88.00.4F.00.09 同带此
FWSECLIC，所以链不是某张特殊卡专属）。对象偏移是从**输入 ROM 自己的 InfoROM 链**推导的，
不是硬编码；InfoROM 校验和（NVIDIA legacy 算法）重算后写入。

## 两版 ROM 的 payload（各 4 笔 PRI 写，链结构相同）

| # | 地址 | A 版 | B 版 | 语义 |
|---|---|---|---|---|
| 1 | 0x000015F8 | 0xC0DE0001 | 0xC0DE0001 | 标记（NV_PBUS_SW_SCRATCH30，L0 可读，判「链跑没跑」） |
| 2 | 0x021040 | 0x00000001 | 0x00000001 | EN_SW_OVERRIDE 开门 |
| 3 | 0x02184C | 0x00000001 | 0x00000001 | CTRL_OPT_TPC GPC3 bit0 ＝ 开 GPC3.TPC0（binning 留，大概率活） |
| 4 | 0x021854 / 0x021040 | 0x00000004 | 0x00000001 | A：CTRL_OPT_TPC GPC5 bit2 ＝ 开 GPC5.TPC2（出廠判死，赌件）；B：开门重写（幂等保险） |

目标：B ＝ 80+1 = 82 SM；A ＝ 80+2 = 84 SM。背景见 `sm_unlock_probe/README.md`
（80 SM ＝ 84 die − 2 颗 TPC；运行期 override 写被丢，才走 ROM 路）。

## 可复现配方

```
# 基线：stock_1db6_20261130_fullchip.bin（c1d9ab33…71dd）
python3 tools/build_payload.py <stock> <out> \
  --object ULF --mpop-order high --resume 0x49BD \
  # B 版:
  --write 0x15F8=0xC0DE0001 --write 0x21040=1 --write 0x2184C=1 --write 0x21040=1
  # A 版（第 4 笔换成）:
  --write 0x15F8=0xC0DE0001 --write 0x21040=1 --write 0x2184C=1 --write 0x21854=4
```

工具输出与输入同形（physical NVGI dump 进 → physical 出），本目录文件即按此构建后
补齐到 1 MiB（尾段 stock 本为 FF）。逐 byte 复核：`diff_a_vs_stock.hex` /
`diff_b_vs_stock.hex`（各 79 处：0x052032-34 对象头/校验和 + 0x05748C-0x05755F 链载荷区）。

## v4/v5（2026-12-02，源碼重扫双勘误后重建）

A/B 的目标写对照 hwref 源碼定义发现两处错误：
1. **地址错**：`CTRL_OPT_TPC_GPC(i) = 0x21838 + i*4`（dev_fuse.h:2806）；A/B 写的 0x2184C/0x21854 实际落在 GPC(10)/GPC(14)（本卡只有 GPC0-7）＝写进空槽；
2. **极性错**：该寄存器**写 1 = DISABLE、写 0 = 启用**（源碼 consumer 逻辑），A/B 写 1/4 恰是「禁用」方向。
（读侧 STATUS `0x21C38 + i*4` 一路都用对了。）

v4/v5 按正确地址与极性重写（写后需 GPU reset 生效）：

| # | 地址 | v4（84SM） | v5（82SM） | 语义 |
|---|---|---|---|---|
| 1 | 0x000015F8 | 0xC0DE0001 | 0xC0DE0001 | 记号（链有没有跑） |
| 2 | 0x00021040 | 1 | 1 | EN_SW_OVERRIDE 开门 |
| 3 | **0x00021840** | 0 | 0 | CTRL_OPT_TPC GPC(3)：写 0 ＝ 启用该 GPC 内被禁的 TPC（目标 +2 SM） |
| 4 | 0x00021848 / 0x000015F8 | 0 | 0xC0DE0001 | v4：GPC(4) 同向写（目标 +4 SM，赌件）；v5：记号填充（砍赌件，零副作用） |

**v5 ＝ 最终版（待测）**：只开 GPC(3)、砍掉 GPC(4) 赌件；链结构与 A/B/v4 完全相同
（4 槽、resume 0x49BD、mpop-order high），不引入任何新 gadget/结构变量。v4 留存备查。

```
python3 tools/build_payload.py stock_1db6_20261130_fullchip.bin custom_v5_82sm_20261202_fullchip.bin \
  --object ULF --mpop-order high --resume 0x49BD \
  --write 0x15F8=0xC0DE0001 --write 0x21040=1 --write 0x21840=0 --write 0x15F8=0xC0DE0001
# v4：末笔改 --write 0x21848=0
```

门禁：IMEM sha256 前 16 位 `9e5999d78b0fd81b` 同 build；epilogue self-check 绿；物件校验和重算。

### v5 烧录后判读（冷开机＋风扇就位＋驱动加载前先读）

读：0x15F8（记号）、0x21040（门）、0x21840（override）、0x21C44（GPC3 STATUS）。

| 0x15F8 | 0x21840 | SM | 判读 |
|---|---|---|---|
| C0DE0001 | 0 | **82** | 赢：熔丝层吃得到反向翘，目标 TPC 活 |
| C0DE0001 | 0 | 80 | 单向阀定案：写落地但硬件不认「0=启用」→ ROM 路「开」方向收敛 |
| C0DE0001 | 原值 | 80 | L3 写被挡（PRIV_LEVEL 牆）→ 补读 0x210FC 佐证 |
| 原值 | 原值 | 80 | 链没跑 → ROM 结构/映射嫌疑（结构＝A/B 同款） |
| 读不到/挂死 | — | — | 冷开机复原；先抢读记号再判 |

## 实测结果（2026-11-30，详见 ../logs/actions_20261130.md）

- A 版：开機枚舉正常 → VM 驱动 `RmInitAdapter failed! (0x31)` 循环 → t≈382s PCIe link 死（AER Fatal + SDES）
- B 版：开機存活、link 正常（Gen3 x8）→ 同样 `RmInitAdapter (0x31)` ×570，驱动接不下
- 烧回 stock：一次 266s link 死（当时无风扇，判热当）；上风扇冷开机后恢复，AER 干净
- SM 数从未超过 80；标记寄存器 0x15F8 两次都来不及读（link 死/驱动失败后 config 半死）
- 根因未定：链结构与目标写尚未分离验证。**下一步**：烧 A/B 后先读 0x15F8（L0 可读，驱动无关）
  判「链跑没跑」，再读 0x21040/0x2184C 判「写落没落地」，才能切分链错 vs 写语义错
- 全程 RAM 级写入，stock 回滚即完全复原；本次实验零永久伤害
- 12-02 现状：v5（待测）尚未烧录，卡仍在 stock ROM 稳定运行；本节 A/B 结论为历史实测记录

## 适用边界
- 仅在本卡（1db6 / 88.00.7E）构建并实测；他卡需工具的门禁自行通过（对象偏移/签名都会重推）
- 烧录前必须先读全片备份（本目录 stock 即范例）；回滚＝回刷 stock
- 整片 1 MiB 烧录免「内容区/全片」换算；nvflash 只认内容区（338,432 B）

## 授权
- stock dump：NVIDIA 原厂映像，原样存档（VBIOS 88.00.7E）
- A/B/v4/v5 版：基于 stock 的派生实验映像，随本包 **限非商用**
- 构建工具：duggasco/CMP100-210（PolyForm Noncommercial 1.0.0）
