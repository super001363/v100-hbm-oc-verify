# SM 数量探针（TPC 熔丝 + override 平面写入测试）

V100-PCIe-32GB（1DB6）= 80 SM = 84 die − 2 颗 TPC（GPC3.TPC0、GPC5.TPC2 出厂熔丝）。
本目录验证「运行期 override 能不能补回这 2 颗」——**结论：不能（零）**。

## 寄存器（BAR0 偏移）
| 地址 | 含义 | 实测值 |
|---|---|---|
| 0x21C1C | GPC_DISABLED | 0x00000000（8 个 GPC 全在） |
| 0x21C44 | TPC_DISABLED GPC3/4 | 0x00000001（GPC3.TPC0 熔丝关） |
| 0x21C4C | TPC_DISABLED GPC5/6 | 0x00000004（GPC5.TPC2 熔丝关） |
| 0x21838 | CTRL_OPT_TPC[0]（override 平面） | 0，**写 1 被丢弃（读回 0）** |
| 0x2184C | CTRL_OPT_TPC[2] | 0，写被丢弃 |
| 0x21040 | override 门 | 0，**写 1 被丢弃** |
| 0x213F0 | FUSE_OVR_DIS | 0（没锁） |
| 0x21584 | DEVID_OVR_DIS | 1（锁） |
| 0x21D38 | FBP_DISABLED | 0 |
| 0x21514 | GPC3_DEFECTIVE | 0x00000000（TPC0 非真壞） |
| 0x215AC | GPC5_DEFECTIVE | 0x00000004（TPC2 出廠判死） |
| 0x2176C / 0x21774 | GPC3 / GPC5_DISABLE | 0x00000001 / 0x00000004 |

## 脚本
- `fuse_read_probe.sh` —— 只读。驱动载著即可跑，**零停机零风险**，随时可补跑当时间戳证据。
- `ctrl_write_test.sh` —— 写入测试。需停服务＋rmmod nvidia＋重载（本机 ~30 秒停机）。
  三笔写（0x21838、0x21040、复写 0x21838）全部读回 0 = 被丢；重载后 SM=80 不变。
  方法学差异：2026-11-29 重跑 rmmod 后驱动栈残留 2 个模组，11-28 原跑全卸除；两次写全被丢弃，结论一致。
- `tpc_defmap_probe.py` —— 只读。读 DEFECTIVE/DISABLE/STATUS 交叉组，逐颗判 2 个 TPC 的「坏法」（真死 vs binning）。需要一个唯讀 BAR0 探针模组 `gvprobe.ko`（只给 READ32 ioctl、无写；模组源码未含在本包，STATUS 平面也可由 `fuse_read_probe.sh` 的 /dev/mem 路覆盖）。

## 结果 log（2026-11-29）
- `logs/read_20261129.log` —— 只读探针（05:49 UTC）
- `logs/write_20261129.log` —— 写入测试（05:51 UTC，SM=80，服务已拉回）
- `logs/defmap_20261129.log` —— DEFECTIVE/DISABLE 交叉读（13:35 UTC；log 为原样输出，末尾判词为脚本粗判，精读见下）
- `logs/zw_20261130.log` —— 扩展零写入（2026-11-30：ROM 链同地址 0x21040/0x2184C/0x21854 三笔全 readback 0＝被丢，SM=80，服务已拉回）

## 判词
GV100 的 TPC override 平面**主机可读、写被丢弃**——与 HBM 侧（NDIV 可写）不同，SM 数量
没有运行期杠杆。11-30 扩展测试补测了 ROM 链同地址（0x21040/0x2184C/0x21854）：同样全丢，
平面内无逐寄存器权限差异。要补 +2/+4 SM 只剩 SEC2/FWSECLIC ROP ROM 路（L3 写入是否过墙未知，另一条工作线）。

DEFECTIVE/DISABLE 交叉读（defmap_20261129.log）显示 2 个 TPC 的「坏法」不同：**GPC3.TPC0＝纯 binning**（仅
DISABLE、DEFECTIVE=0，矽片大概率活）；**GPC5.TPC2＝出廠判死**（DEFECTIVE+DISABLE 都亮）。即 +2 里大概率
生效的是 GPC3.TPC0 那颗；GPC5.TPC2 那颗赌的是出廠已判死的矽片。

## 授权
MIT（本目录全部）。
