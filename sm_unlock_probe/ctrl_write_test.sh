#!/bin/bash
# SM 数量 override 平面写入测试（GV100 CTRL_OPT_TPC / 0x21040 门）
# 2026-11-28 实验的重现版；2026-11-29 实跑（logs_write_20261129.txt）。
# 前置：root；GPU 上的推理服务先停（本例 systemctl stop llama-v100，换成你自己的服务名）。
# 风险：写错位可能临时禁用一颗好 TPC——写 0 或重载驱动/冷开机即复原（RAM 寄存器）。
set -u
echo "=== SM CTRL write test $(date -u +%FT%TZ) ==="
sudo systemctl stop llama-v100 || true
for m in nvidia_uvm nvidia_drm nvidia_modeset nvidia; do rmmod $m 2>/dev/null; done
echo "nvidia modules left: $(lsmod | grep -c nvidia)"

BDF=$(lspci -d 10de: | awk '{print $1}' | head -1)
PHYS=$(setpci -s "$BDF" BASE_ADDRESS_0.l | cut -d: -f2)
B=$(python3 -c "print(hex(int('$PHYS',16)&~0xF))")
echo "BDF=$BDF BAR0=$B"

d(){ python3 - "$B" "$1" <<PY
import sys
base, off = int(sys.argv[1],16), int(sys.argv[2],16)
m = open('/dev/mem','rb',buffering=0); m.seek(base+off); d=m.read(4); m.close()
print("R 0x%05X = 0x%08X" % (off, int.from_bytes(d,'little')))
PY
}
w(){ python3 - "$B" "$1" "$2" <<PY
import sys
base, off, v = int(sys.argv[1],16), int(sys.argv[2],16), int(sys.argv[3],16)
m = open('/dev/mem','r+b',buffering=0); m.seek(base+off)
m.write(v.to_bytes(4,'little')); m.flush()
m.seek(base+off); rb = int.from_bytes(m.read(4),'little'); m.close()
print("W 0x%05X <- 0x%08X, readback=0x%08X" % (off, v, rb))
PY
}
echo "--- baseline ---"; d 0x21838; d 0x21040; d 0x21c44; d 0x21c4c
echo "--- A2: GPC0.TPC0 ctrl=1 ---"; w 0x21838 0x00000001; d 0x21838; d 0x21c38
echo "--- C: gate 0x21040=1 ---"; w 0x21040 0x00000001; d 0x21040; w 0x21838 0x00000001; d 0x21838
echo "--- restore ---"; w 0x21838 0x00000000; w 0x21040 0x00000000; d 0x21838; d 0x21040

for m in nvidia nvidia_uvm nvidia_modeset nvidia_drm; do modprobe $m 2>/dev/null; done
sleep 3
echo "SM count (ctypes cuDeviceGetAttribute):"
python3 - <<PY
import ctypes
cu = ctypes.CDLL('libcuda.so.1')
cu.cuInit(0)
dev = ctypes.c_int(0); cu.cuDeviceGet(ctypes.byref(dev), 0)
n = ctypes.c_int(0)
cu.cuDeviceGetAttribute(ctypes.byref(n), 16, dev)
print("SM =", n.value)
PY
sudo systemctl start llama-v100 || true
echo "service restarted $(date -u +%FT%TZ)"
