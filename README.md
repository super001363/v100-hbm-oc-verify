# V100-PCIe HBM 显存超频验证包（2026-11-28）

适用：Tesla V100-PCIe（GV100），Linux + NVIDIA 驱动。实卡验证：1db6；
BDF 自动搜索另含 1db1/1db9（规格未验证，脚本会标注）。
核心工具来自 duggasco/CMP100-210（`hbm_mclk_switch.py`，16 FBPA 直写 HBMPLL NDIV）。

## 背景（一句话版）
GV100 的 HBM 时钟 = 13.5 MHz × NDIV（出厂 NDIV=65 → 877.5 MHz）。
寄存器 0x9A08FC (PRIV_MASK)=0xFF 时 L0 主机可直写，无需 L3/ROM/签名工具链。
实测阶梯（V100-PCIe-32GB，1DB6）：65→802 GB/s；75→926.5 GB/s（+15.6%）；82→1107 MHz 稳定运行；83→1120.5 MHz 初判不稳、12-01 复测稳定现常驻（见 REVISIONS.md）。

## 要求
- root，且**有 BAR0 直接读写权（CAP_SYS_RAWIO）**：裸机 Linux root，或 QEMU/KVM 完整 PCIe 直通（VFIO）的 VM。**云厂商 / vGPU / 无宿主 BAR0 映射的 Docker** 会映射失败或被 Hypervisor 拦截——那是虚拟化层级限制，不是脚本失效（脚本会在体检阶段报 `resource0` 打不开）。
- NVIDIA 驱动已加载（nvidia-smi 可用）
- python3（stdlib 即可）
- 可选：nvcc（CUDA toolkit，用于编译 bwtest / memtest）
- **GPU 完全空闲是硬性门槛**：0% util / 0 MiB in use / 0 compute 进程，脚本不满足直接拒跑（unknown 状态按不空闲处理）。带载切 SREF 实测 Xid 325，还可能 HBM2 汇流排失步、整卡掉线。逃生口 `--i-know-the-gpu-is-idle`（自负风险）。
- **散热**：V100 被动散热器依赖机箱高静压风扇；家用静默机壳拉高显存频率后，满载期间监控 mtemp，控制在 83–85°C 以内，超了就回退 NDIV。

## 用法
```
# 1) 只读体检 + 基线带宽（零写入，默认模式）
./v100_hbm_verify.sh

# 2) 体检 + 切到 NDIV=75（1012.5 MHz）+ 复测带宽/memtest
./v100_hbm_verify.sh --switch 75

# 3) 只跑 memtest
./v100_hbm_verify.sh --memtest

# 4) 核心(SM/图形)时钟超频：锁定到某频率（vBIOS Max Clocks Graphics 以内），运行期有效
./v100_hbm_verify.sh --core 1635
# 5) 核心时钟恢复出厂（-rgc 解锁；重载驱动/重启也会自动回退）
./v100_hbm_verify.sh --core stock

# 多卡：BDF=0000:05:00.0 ./v100_hbm_verify.sh
```
HBM（--switch）和核心（--core）可分开跑，也可同次：`./v100_hbm_verify.sh --switch 82 --core 1635`。
核心时钟超频走 `nvidia-smi -lgc`，不改任何寄存器/开机 hook，风险远低于 HBM；收益主要在 prefill/计算密集段，decode（吃显存带宽）帮助小。
**默认从 NDIV=75（1012.5 MHz）起步，不是 82**——82 是参考卡（2018 批次 HBM2e 32GB）实测的甜区，不是所有卡都能盲填：HBM2 颗粒不同批次体质上限不同（早期 2017 批次、部分 16GB 版本、被动风道散热差的卡可能扛不住 1107 MHz）。阶梯流程：先切 75，跑 memtest＋ECC（Volatile/Aggregate 单/双位元全 0）＋温度观察，再逐级 78 → 80 → 82；**每级之间要重开/重置装置**（每次 POST 只切一次；`--allow-repeat-switch` 是实测 Xid 62 的路径，慎用）；任何一级不稳立即回退上一级。
NDIV 超过工具默认硬上限 75：把 `hbm_mclk_switch.py` 里 `ABS_MAX_NDIV = 75` 改成目标值（如 82）再用 `--switch`。

## 验收标准（怎么算数）
1. **以实为准**：看带宽实测 + 寄存器回读（exit survey 16/16 PLL_LOCK），nvidia-smi 的上报时钟只作参考（PMU 账本可能不同步）。
2. 带宽与频率成线性（约 12.3 GB/s 每级 NDIV）。
3. memtest（12GiB×4pass×3）CLEAN；ECC uncorrected 必须 0，corrected 看负载前后增量。
4. 切换后零 Xid（`dmesg | grep -i xid`）。
5. 核心超频：`clocks.sm` 回读等于锁定值 + 带宽不低于出厂基线 + memtest CLEAN + 零 Xid。

## 实测报告图片（完整结论页＋证据页）

**结论页**（核心数据、NDIV 阶梯表、四条硬性边界、技术要点）：

![V100 HBM OC 结论页](images/report_p1.png)

**证据页**（开机 hook 日志、nvidia-smi 1107MHz、bwtest 实测、ECC 验证、NDIV=83 回退记录）：

![V100 HBM OC 证据页](images/report_p2.png)

## 安全栏（必读）
- **每次 POST（开机）只切一次**。同一次开机切第二次 = Xid 62 + RM 死锁风险（作者参考卡实测，恢复要 SBR/VM 重开）。脚本有守卫拦，别绕过。
- **切换前 GPU 必须完全空闲**：0% util / 0 MiB in use / 0 compute 进程，硬性门槛，不满足直接拒跑（unknown 状态按不空闲处理；逃生口 `--i-know-the-gpu-is-idle` 自负风险）。带载切换 = HBM2 汇流排失步风险（Xid 325 / 掉卡）。
- **满载期间同步监控温度**（`nvidia-smi --query-gpu=temperature.gpu`）：参考卡 @NDIV=82 实测 82°C/238W，已贴近 HBM2 热保护区间；**控制在 83–85°C 以内**，冲过头 = 硬件热保护降频或 ECC 错误，直接回退 NDIV。被动风道卡（家用静默机壳/改装风扇）尤其注意。
- 掉链/不稳定的恢复 = 断电重开（PLL 回出厂 65），熔丝/硬件不受影响。
- 掉电即回出厂频率，无需"回退"操作。

## 文件
| 文件 | 用途 |
|---|---|
| v100_hbm_verify.sh | 主入口（体检→基线→可选切换→复测→报告） |
| hbm_survey.py | 只读 16 FBPA 调查（NDIV/COEFF/PRIV_MASK/存活） |
| hbm_mclk_switch.py | 切换工具（duggasco 原版，上限 NDIV=75） |
| bwtest.cu | D2D copy 带宽探针（2GiB×10 轮，nvcc 编译） |
| gv100_memtest.cu | 显存 memtest（nvcc 编译，12GiB×4p×3） |
| sm_unlock_probe/ | SM 数量探针：TPC 熔丝只读 + override 写入测试（结论：运行期零收益，详见其 README） |
| core_clock_verify/ | SM 负载时钟验证：FFMA 饱和 kernel＋12-02 实测 log（1635 MHz＝理论峰值 98%，证明实钟） |
| logs/actions_20261130.md | 11-30 动作记录：自定义 ROM A/B 测试、原厂 ROM 恢复与当前状态 |
| REVISIONS.md | 修訂紀錄：上版后的更正与状态更新 |

## 实测参照（V100-PCIe-32GB / 1DB6 / 驱动 580.178.04）
```
NDIV=65  877.5 MHz   802 GB/s   出厂（本卡为 HBM2，stock=877.5）
NDIV=75  1012.5 MHz  926.5 GB/s +15.6%，memtest CLEAN
NDIV=82  1107.0 MHz  （OC 目标频率）16/16 锁、零 Xid、长期运行；满载 82°C/238W
NDIV=83  1120.5 MHz  11-28 初判不稳，12-01 复测稳定、现常驻（见 REVISIONS.md）
```
## 现状（2026-12-02）
- PCIe：LnkCap Gen3 x16 / LnkSta Gen3 x8（实测，与 Gen2 x16 带宽等值），AER 干净
- 常驻：NDIV=83（1120.5 MHz，开机 hook）＋核心负载 1635 / idle 1230（运行期注入 payload；表内标签 1696，实测负载 1635 已验证，见 REVISIONS.md）＋功耗上限 300W；推理端点 http 200
- SM 解锁线：A/B 两版自定义 ROM 实测未成，已回原厂 ROM 并恢复稳定；源碼重扫双勘误后 **v5（82SM）为现役候选、待测**（尚未烧录，判读表见 `roms/`）；见 `logs/actions_20261130.md`、`REVISIONS.md`，ROM 文件与改法见 `roms/`
## 授权
- `hbm_mclk_switch.py` / `gv100_memtest.cu`：duggasco 原作，保留原 **PolyForm Noncommercial 1.0.0**（限非商用，版权头不动）。
- `v100_hbm_verify.sh` / `hbm_survey.py` / `bwtest.cu` / `sm_unlock_probe/`（整个目录）/ `core_clock_verify/`（整个目录）/ `README.md`：本包新增，**MIT**。
- `roms/`：原厂 1 MiB 全片 dump（NVIDIA 原厂映像，原样存档）+ A/B/v4/v5 四版派生实验 ROM + 逐 byte diff + 改法说明，授权细则见该目录 README（限非商用）。
- 全项目**限非商用**（以最严条款为准）；商用需另行取得原作者许可。

## 致谢与来源
特别感谢 **duggasco**：本包的核心切换工具 `hbm_mclk_switch.py`（16 FBPA 直写 HBMPLL NDIV）与显存测试 `gv100_memtest.cu` 均为其原作。他对 GV100/CMP100-210 HBM 时钟结构的逆向工作，是本包一切实测的前提。两文件版权归原作者，保留原 PolyForm Noncommercial 1.0.0 版权头，未做删改；本包在其基础上重新封装并加入验证流程、门槛与文档。

来源：duggasco/CMP100-210（GPL/社区）。
