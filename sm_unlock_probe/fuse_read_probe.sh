#!/bin/bash
# 唯讀探針：讀 GV100 GPC/TPC 熔絲狀態（/dev/mem + 物理位址，不碰 nvidia 驅動）
# 來源：2026-11-28 1DB6 卡實測腳本（原檔未改動）
BDF=$(lspci -d 10de:1db6 | awk '{print $1}' | head -1)
[ -z "$BDF" ] && BDF=$(lspci -d 10de: | awk '{print $1}' | head -1)
echo "GPU BDF (VM視角): $BDF"
PHYS=$(setpci -s "$BDF" BASE_ADDRESS_0.l | cut -d: -f2)
echo "BAR0 物理位址: 0x$PHYS"
B=$(python3 -c "print(hex(int('$PHYS',16)&~0xF))")
echo "BAR0 對齊: $B"
devmem() {
  local off=$1
  python3 - "$B" "$off" <<'PY'
import sys
base, off = int(sys.argv[1],16), int(sys.argv[2],16)
m = open('/dev/mem','rb',buffering=0)
m.seek(base+off)
d = m.read(4)
m.close()
print("0x%08X = 0x%08X" % (off, int.from_bytes(d,'little')))
PY
}
echo "--- GPC/TPC 熔絲狀態 (GV100) ---"
devmem 0x21c1c   # STATUS_OPT_GPC: GPC disable
for i in 0 1 2 3 4 5 6 7; do devmem $((0x21c38 + i*4)); done
echo "--- 其他 ---"
devmem 0x21d38   # STATUS_OPT_FBP
devmem 0x21350   # OPT_GPC_DISABLE fuse (Ampere對應位)
devmem 0x215C4   # OPT_GPC_DEFECTIVE 對應位
