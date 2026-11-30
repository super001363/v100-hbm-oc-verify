#!/bin/bash
# SPDX-License-Identifier: MIT
# V100 HBM mclk verify — default READ-ONLY (survey + bandwidth baseline)
#   ./v100_hbm_verify.sh                 survey + BW baseline (zero writes)
#   ./v100_hbm_verify.sh --switch 75     survey + BW -> switch -> BW + memtest
#   ./v100_hbm_verify.sh --core 1635     核心(SM/图形)时钟锁定 1635MHz -> BW + memtest
#   ./v100_hbm_verify.sh --core stock    核心时钟恢复出厂（-rgc 解锁）-> BW + memtest
#   ./v100_hbm_verify.sh --memtest       survey + memtest only
#   BDF=0000:05:00.0 ./v100_hbm_verify.sh   (pick a specific V100)
# 注意: --switch(HBM)与 --core(核心)可同次或分开跑；核心时钟是运行期锁定，
#       重载驱动/重启即回退，无需改开机 hook；HBM NDIV 才需要重启生效。
set -u
cd "$(dirname "$0")"
SWITCH=""
CORE=""
DO_MEMTEST=0
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
  case "${args[$i]}" in
    --switch)  SWITCH="${args[$((i+1))]:-}" ;;
    --core)    CORE="${args[$((i+1))]:-}" ;;
    --memtest) DO_MEMTEST=1 ;;
  esac
done
[ -n "$SWITCH" ] && DO_MEMTEST=1
[ -n "$CORE" ] && DO_MEMTEST=1

[ "$(id -u)" = 0 ] || { echo "请用 root 运行"; exit 1; }
command -v nvidia-smi >/dev/null || { echo "找不到 nvidia-smi（驱动没装？）"; exit 1; }

# --- find BDF ---
if [ -z "${BDF:-}" ]; then
  BDF=$(lspci -d 10de:1db6,10de:1db1,10de:1db9 2>/dev/null | awk '{print $1}' | head -1)
fi
if [ -z "${BDF:-}" ]; then echo "lspci 没找到 V100（10de:1db1/1db6/1db9），可用 BDF=xx:xx.x 指定"; exit 1; fi
echo "=== V100 HBM verify | BDF=$BDF | $(date '+%F %T') ==="
nvidia-smi --query-gpu=index,name,driver_version --format=csv,noheader

# --- 型号 / device ID / 规格（带宽实测的对照基准）---
DEVID=$(lspci -s "$BDF" 2>/dev/null | awk '{print $3}' | tr 'A-F' 'a-f')
echo "PCI device ID: ${DEVID:-unknown}"
case "${DEVID:-}" in
  10de:1db6)
    echo "规格（本包已验证, V100-PCIe-32GB HBM2e）: 4096-bit；出厂 NDIV=65（877.5 MHz）理论 ≈900 GB/s"
    echo "理论公式: NDIV × 13.5 MHz × 4096-bit DDR ≈ NDIV × 13.824 GB/s（65→899 / 75→1037 / 82→1134）"
    ;;
  *)
    echo "规格: device ID 不在本包已验证范围（已验证：10de:1db6），理论值按卡型规格表对照（实测÷理论 ≈85–90% 属正常）"
    ;;
esac

# --- idle check（硬性门槛：0% util / 0 MiB in use / 0 compute 进程）---
APPS=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader | wc -l)
line=$(nvidia-smi --query-gpu=index,utilization.gpu,memory.used --format=csv,noheader,nounits \
       | awk -v b="$BDF" 'index($2, b) {print; exit}')
read -r IDX UTIL MEM <<<"$line"
IDLE_OK=1
if [ "$APPS" -gt 0 ] || [ "${UTIL:-0}" -gt 0 ] || [ "${MEM:-0}" -gt 0 ]; then
  IDLE_OK=0
  echo "⚠ GPU 未空闲：compute 进程 $APPS 个 / util ${UTIL:-?}% / 显存 ${MEM:-?} MiB"
fi

run_survey() {
  echo; echo "--- 调查（只读）---"
  python3 hbm_survey.py "$BDF"
}
run_bw() {
  if command -v nvcc >/dev/null; then
    [ -x ./bwtest ] || nvcc -O3 -arch=sm_70 -o bwtest bwtest.cu || { echo "bwtest 编译失败"; return; }
    echo; echo "--- 带宽实测 ---"
    ./bwtest; ./bwtest
  else
    echo; echo "--- 带宽：没找到 nvcc，跳过（装 CUDA toolkit 后才有这段）---"
  fi
}
run_memtest() {
  if command -v nvcc >/dev/null && [ "$DO_MEMTEST" = 1 ]; then
    [ -x ./gv100_memtest ] || nvcc -O3 -arch=sm_70 -o gv100_memtest gv100_memtest.cu || { echo "memtest 编译失败"; return; }
    echo; echo "--- MEMTEST 12GiB x4pass x3 ---"
    ./gv100_memtest 12 3
  fi
}

run_survey
run_bw

if [ -n "$SWITCH" ]; then
  [ "$IDLE_OK" = 1 ] || { echo "⛔ GPU 未空闲（门槛：0 进程 / 0% util / 0 MiB；带载切 SREF 会触发 Xid 325），取消切换"; exit 2; }
  echo; echo "--- 切换到 NDIV=$SWITCH ---"
  python3 hbm_mclk_switch.py "$BDF" --ndiv "$SWITCH" --allow-overclock --apply || { echo "切换失败"; exit 3; }
  echo "当前温度: $(nvidia-smi -i "${IDX:-0}" --query-gpu=temperature.gpu --format=csv,noheader)（满载期间建议 ≤83–85°C，超了就回退 NDIV）"
  run_survey
  run_bw
  run_memtest
fi

if [ -n "$CORE" ]; then
  [ "$IDLE_OK" = 1 ] || { echo "⛔ GPU 未空闲（门槛：0 进程 / 0% util / 0 MiB），取消核心超频"; exit 2; }
  if [ "$CORE" = "stock" ]; then
    echo; echo "--- 核心时钟恢复出厂（-rgc 解锁）---"
    nvidia-smi -i "$BDF" -rgc || { echo "解锁失败"; exit 3; }
  else
    case "$CORE" in (*[!0-9]*) echo "核心频率要数字(MHz)或 stock"; exit 2;; esac
    maxclk=$(nvidia-smi -i "$BDF" -q -d CLOCK 2>/dev/null | awk '/Max Clocks/{f=1;next} f&&/Graphics/{print $NF; exit}')
    if [ -n "$maxclk" ] && [ "$CORE" -gt "$maxclk" ]; then
      echo "⚠ $CORE 超过 vBIOS Max Clocks Graphics($maxclk MHz)，大概率被拒或悄悄降频"
    fi
    echo; echo "--- 核心(SM/图形)时钟锁定 ${CORE} MHz（-lgc，运行期有效）---"
    nvidia-smi -i "$BDF" -lgc "$CORE,$CORE" || { echo "锁定失败"; exit 3; }
    sleep 1
    echo "锁定后实测 SM 时钟: $(nvidia-smi -i "$BDF" --query-gpu=clocks.sm --format=csv,noheader)"
  fi
  run_survey
  run_bw
  run_memtest
fi

# 只带 --memtest（没切 HBM 也没动核心）时在这里补跑
if [ "$DO_MEMTEST" = 1 ] && [ -z "$SWITCH" ] && [ -z "$CORE" ]; then
  run_memtest
fi

echo; echo "--- Xid 检查 ---"
dmesg 2>/dev/null | grep -i xid | tail -5 || echo "（dmesg 读不了）"
echo; echo "=== 完成 $(date '+%F %T') ==="
echo "判定：带宽随 NDIV 线性（约 12.3 GB/s 每级）+ exit survey 16/16 PLL_LOCK + memtest CLEAN + 零 Xid = 通过"
echo "带宽基准：实测 ÷ 理论（理论值取开头规格块对应卡的数值）≈85–90% 属正常（1db6 例：出厂 65 理论 899，实测 802 = 89%）"
echo "核心超频判定：clocks.sm 回读=锁定值 + BW 不低于出厂基线 + memtest CLEAN + 零 Xid = 通过"
