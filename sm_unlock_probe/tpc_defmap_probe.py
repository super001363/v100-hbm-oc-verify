#!/usr/bin/env python3
"""gvprobe3 — V100 TPC 解鎖空間勘查 Step A（唯讀，2026-10-21）

用途：讀 GV100 熔絲區塊的 DEFECTIVE / DISABLE / STATUS / 權限閘暫存器，
判定被關掉的 2 個 TPC（GPC3.TPC0、GPC5.TPC2）是「真壞」還是「只是關著」，
以及 NVIDIA 軟覆蓋（EN_SW_OVERRIDE）路在不在。
偏移全部來自洩漏包官方標頭 volta/gv100/dev_fuse.h（非推導）。
純唯讀（走 gvprobe.ko 的 READ32 ioctl，無任何寫入）。

跑法（8288 VM 內，root）：
    sudo python3 gvprobe3.py 2>&1 | tee gvprobe3_$(date +%Y%m%d_%H%M).log
"""
import fcntl
import os
import struct
import sys

GP_IOC_MAGIC = 0x56  # 'V'
GP_IOC_INFO = (0 << 30) | (0 << 16) | (GP_IOC_MAGIC << 8) | 1
GP_IOC_READ32 = (3 << 30) | (12 << 16) | (GP_IOC_MAGIC << 8) | 2

# --- 官方偏移（leak: self/.../hwref/volta/gv100/dev_fuse.h 行號見報告）---
REGS = [
    ("EN_SW_OVERRIDE",      0x021040, "軟覆蓋總開關 bit0=1 代表已被開"),
    ("FUSECTRL_PRIV_MASK",  0x0210F8, "bits[6:4] 寫保護; 7=全鎖"),
    ("PRIV_SEC_EN",         0x021434, "bit0=1 代表priv安全熔絲已燒"),
    ("SEC_FUSE_WDATA_SEC",  0x02148C, "bit0=1 WDATA 鎖死"),
    ("SEC_FUSE_CTRL_SEC",   0x0215B4, "bit0=1 FUSECTRL 鎖死"),
    ("GPC3_DEFECTIVE",      0x021514, "bit0=1 → GPC3.TPC0 真壞(死案)"),
    ("GPC5_DEFECTIVE",      0x0215AC, "bit2=1 → GPC5.TPC2 真壞(死案)"),
    ("GPC0_DEFECTIVE",      0x0215C8, "對照用"),
    ("GPC1_DEFECTIVE",      0x021508, "對照用"),
    ("GPC2_DEFECTIVE",      0x02150C, "對照用"),
    ("GPC4_DEFECTIVE",      0x021564, "對照用"),
    ("GPC3_DISABLE",        0x02176C, "bit0 應=1(TPC0被關)"),
    ("GPC5_DISABLE",        0x021774, "bit2 應=1(TPC2被關)"),
    ("GPC0_DISABLE",        0x021760, "對照用"),
    ("GPC1_DISABLE",        0x021764, "對照用"),
    ("GPC2_DISABLE",        0x021768, "對照用"),
    ("GPC4_DISABLE",        0x021770, "對照用"),
    ("GPC5_DISABLE_CP",     0x0214CC, "含校驗位版本 對照"),
    ("GPC3_DISABLE_CP",     0x0213D8, "含校驗位版本 對照"),
]
STATUS_BASE = 0x021C38   # NV_FUSE_STATUS_OPT_TPC_GPC(i) — RM 讀的就是這組
GPC_N = 6                # GV100 官方幾何: 6 GPC x 7 TPC (DATA 6:0)


def hw_open():
    fd = os.open("/dev/gvprobe", os.O_RDONLY)
    info = bytearray(4 + 16 * 4)
    fcntl.ioctl(fd, GP_IOC_INFO, info, True)
    count = struct.unpack_from("<I", info)[0]
    if not count:
        os.close(fd)
        sys.exit("no NVIDIA GPUs seen by gvprobe")
    return fd, info, count


def hw_rd(fd, idx):
    def rd(off):
        buf = bytearray(struct.pack("<III", idx, off, 0))
        fcntl.ioctl(fd, GP_IOC_READ32, buf)
        return struct.unpack_from("<I", buf, 8)[0]
    return rd


def main():
    fd, info, count = hw_open()
    rd = hw_rd(fd, 0)
    print("gvprobe3 Step A — V100 TPC unlock survey (READ-ONLY)")
    print(f"GPUs seen: {count}\n")
    vals = {}
    for name, off, note in REGS:
        v = rd(off)
        vals[name] = v
        print(f"  {name:20s} @0x{off:06x} = 0x{v:08x}   # {note}")

    print("\nSTATUS array (RM 視角, bit=1 該 TPC 被關):")
    tot_dis = 0
    for g in range(GPC_N):
        s = rd(STATUS_BASE + 4 * g) & 0x7F
        tot_dis += bin(s).count("1")
        bits = [i for i in range(7) if s >> i & 1]
        print(f"  GPC{g}: 0x{s:02x}  disabled TPCs: {bits if bits else '-'}")
    print(f"  → disabled TPC 總數 = {tot_dis}  (期望 2 → 80 SM)")

    print("\n判定（逐 TPC；判定邏輯 2026-11-29 精修為逐顆判讀）：")
    for label, key, bit in (("GPC3.TPC0", "GPC3_DEFECTIVE", 0x01),
                            ("GPC5.TPC2", "GPC5_DEFECTIVE", 0x04)):
        if vals[key] & 0x7F & bit:
            print(f"  ✗ {label}: DEFECTIVE 位亮 → 出廠判死（矽片真壞）")
        else:
            print(f"  ✓ {label}: DEFECTIVE=0、僅 DISABLE → 純 binning，矽片大概率活")
    pm = (vals["FUSECTRL_PRIV_MASK"] >> 4) & 0x7
    print(f"  寫保護 bits[6:4] = 0b{pm:03b} "
          + ("(全開=寫入會被擋，軟覆蓋需先確認能否降)" if pm == 7 else "(有縫隙，寫入可能過)"))
    print(f"  EN_SW_OVERRIDE 現值 bit0 = {vals['EN_SW_OVERRIDE'] & 1}")
    os.close(fd)


if __name__ == "__main__":
    main()
