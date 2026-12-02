# -*- coding: utf-8 -*-
"""FFMA 饱和探针：紧循环纯计时（smi 背景采样），blocks 可调。
用途：验证 SM 负载时钟实钟（全 SM 灌满量 TFLOPS，对照理论峰值反推）。
用法: sudo -n python3 ffma_sat2.py <blocks> <seconds>    # 建议 160 20，卡须完全无负载
判读：TFLOPS = 纯 kernel 时长。80 SM 卡示例：实钟 1635 MHz → 160 blocks 应 ~16.4（理论峰值 16.74）；
     实钟仅 ~1230 MHz → 不管占用率都卡 ~12.6 以下。
"""
import ctypes as C
import glob
import os
import subprocess
import sys
import threading
import time

D = os.path.dirname(os.path.abspath(__file__))
BLOCKS = int(sys.argv[1]) if len(sys.argv) > 1 else 160
secs = float(sys.argv[2]) if len(sys.argv) > 2 else 20.0

for cand in ("libcuda.so.1",) + tuple(glob.glob("/usr/lib/x86_64-linux-gnu/libcuda.so*")):
    try:
        cu = C.CDLL(cand)
        break
    except OSError:
        continue
else:
    raise SystemExit("libcuda not found")


def bind(name, args):
    f = getattr(cu, name)
    f.argtypes = args
    f.restype = C.c_int
    return f


init = bind('cuInit', [C.c_uint])
dev_get = bind('cuDeviceGet', [C.POINTER(C.c_int), C.c_int])
ctx_ret = bind('cuCtxCreate_v2', [C.POINTER(C.c_void_p), C.c_uint, C.c_int])
mod_load = bind('cuModuleLoadDataEx', [C.POINTER(C.c_void_p), C.c_char_p, C.c_uint,
                                      C.c_void_p, C.c_void_p])
mod_fn = bind('cuModuleGetFunction', [C.POINTER(C.c_void_p), C.c_void_p, C.c_char_p])
cu.cuMemAlloc_v2.argtypes = [C.POINTER(C.c_uint64), C.c_size_t]
cu.cuMemAlloc_v2.restype = C.c_int
cu.cuMemcpyDtoH_v2.argtypes = [C.c_void_p, C.c_uint64, C.c_size_t]
cu.cuMemcpyDtoH_v2.restype = C.c_int
launch = bind('cuLaunchKernel', [C.c_void_p] + [C.c_uint] * 7 +
              [C.c_void_p, C.POINTER(C.c_void_p), C.c_void_p])
ctx_sync = bind('cuCtxSynchronize', [])

assert init(0) == 0, 'cuInit failed'
dev = C.c_int()
assert dev_get(C.byref(dev), 0) == 0, 'cuDeviceGet failed'
ctx = C.c_void_p()
_rc = ctx_ret(C.byref(ctx), 0, dev.value)
if _rc != 0:
    raise SystemExit('cuCtxCreate rc=%d' % _rc)
mod = C.c_void_p()
ptx = open(os.path.join(D, 'flops.ptx'), 'rb').read()
_rc = mod_load(C.byref(mod), ptx, 0, None, None)
if _rc != 0:
    raise SystemExit('cuModuleLoadDataEx rc=%d' % _rc)
fn = C.c_void_p()
assert mod_fn(C.byref(fn), mod, b'flops') == 0, 'cuModuleGetFunction failed'
out = C.c_uint64()
assert cu.cuMemAlloc_v2(C.byref(out), 4) == 0, 'cuMemAlloc failed'
po = C.c_uint64(out.value)
ITERS = 200000
pi = C.c_uint(ITERS)
params = (C.c_void_p * 2)(C.c_void_p(C.addressof(po)), C.c_void_p(C.addressof(pi)))
THREADS, CHAINS = 1024, 8
FLOP_PER_LAUNCH = float(BLOCKS) * THREADS * ITERS * CHAINS * 2

smi_log = []
stop_flag = False


def smi_thread():
    while not stop_flag:
        try:
            s = subprocess.run(
                ['nvidia-smi', '--query-gpu=utilization.gpu,clocks.sm,power.draw,temperature.gpu',
                 '--format=csv,noheader'], capture_output=True, text=True, timeout=10
            ).stdout.strip()
            smi_log.append(s)
        except Exception:
            pass
        time.sleep(3)


t = threading.Thread(target=smi_thread, daemon=True)
t.start()

b = C.c_float()


def result():
    cu.cuMemcpyDtoH_v2(C.byref(b), po, 4)
    return b.value


print('blocks=%d start: %s' % (BLOCKS, subprocess.run(
    ['nvidia-smi', '--query-gpu=clocks.sm,power.draw,temperature.gpu', '--format=csv,noheader'],
    capture_output=True, text=True, timeout=10).stdout.strip()))

t0 = time.time()
total_launches = 0
bad = 0
while time.time() - t0 < secs:
    for _ in range(8):
        launch(fn, BLOCKS, 1, 1, THREADS, 1, 1, 0, None, params, None)
    ctx_sync()
    total_launches += 8
    if result() != 8.0:
        bad += 1
        print('BAD RESULT - aborting')
        break
stop_flag = True
wall = time.time() - t0
tflops = total_launches * FLOP_PER_LAUNCH / wall / 1e12
print('RESULT blocks=%d tflops=%.2f bad=%d launches=%d' % (BLOCKS, tflops, bad, total_launches))
for s in smi_log[-6:]:
    print('  smi: ' + s)
