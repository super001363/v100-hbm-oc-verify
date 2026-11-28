#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# GV100 HBMPLL survey — READ-ONLY (port of duggasco hbm_mclk_switch survey, no writes)
import mmap, os, struct, sys
bdf = sys.argv[1]
parts = bdf.strip().lower().split(":")
if len(parts) == 2:
    bdf = "0000:" + ":".join(parts)
elif len(parts) == 3:
    bdf = parts[0].zfill(4)[-4:] + ":" + parts[1].zfill(2) + ":" + parts[2]
else:
    sys.exit("BDF 格式不对: %r" % sys.argv[1])
p = "/sys/bus/pci/devices/%s/resource0" % bdf
try:
    fd = os.open(p, os.O_RDWR | os.O_SYNC)
    mm = mmap.mmap(fd, 16 << 20, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE)
    os.close(fd)
except OSError as e:
    sys.exit("⛔ resource0 打不开（%s）——通常是 BAR0 无直接映射权（容器/vGPU/云上/无 CAP_SYS_RAWIO），\n"
             "   属虚拟化层级限制，非本工具 bug" % e)
rd = lambda o: struct.unpack_from("<I", mm, o)[0]
print("BOOT0        = 0x%08X" % rd(0x000000))
print("PRIV_MASK    = 0x%08X" % rd(0x9A08FC))
print("BCAST_ALERT  = 0x%08X" % rd(0x9A0590))
print("BCAST_SREF   = 0x%08X" % rd(0x9A031C))
print("BCAST_CFG    = 0x%08X" % rd(0x9A3C90))
print("BCAST_COEFF  = 0x%08X" % rd(0x9A3C98))
print("DDLL_CAL     = 0x%08X" % rd(0x9A11DC))
print("FBPA   CFG         COEFF       NDIV  MDIV PLDIV  bits")
BITS = [("ENABLE",0),("EN_LCKDET",3),("LOCK_OVERRIDE",4),("PLL_LOCK",5),("EN_FSTLCK",6),("IDDQ",7),("BYPASSPLL",10),("SEL_ALT_DRAMCLK",12)]
alive = 0
for i in range(16):
    c = rd(0x903C90 + i*0x4000); k = rd(0x903C98 + i*0x4000)
    nd = (k >> 8) & 0xFF
    live = (c & 0xFFF00000) != 0xBAD00000 and nd != 0
    alive += live
    on = " ".join(n for n,b in BITS if c >> b & 1)
    print("%4d  0x%08X  0x%08X   %3d   %3d   %2d  %s%s" % (i, c, k, nd, k & 0xFF, (k>>16)&0x3F, on, "  *alive*" if live else ""))
print("alive instances: %d/16" % alive)
