#!/usr/bin/env bash
# Record the active driver / unlock / P2P state for a benchmark mode.
set -uo pipefail
OUT_DIR="${1:?output dir}"
mkdir -p "$OUT_DIR"
{
  echo "time=$(date -Is)"
  echo "system=$(readlink -f /run/current-system)"
  uname -a
  cat /proc/cmdline
  nvidia-smi --query-gpu=index,name,driver_version,memory.total,memory.used --format=csv,noheader || true
  lsmod | grep -E '^(gpu_unlock|nvidia|nvidia_rs)' || true
  if [ -r /sys/module/nvidia_rs/parameters/force_p2p ]; then
    echo "force_p2p=$(cat /sys/module/nvidia_rs/parameters/force_p2p)"
  fi
  nvidia-smi topo -m 2>&1 || true
  nvidia-smi topo -p2p r 2>&1 || true
  nvidia-smi nvlink -s 2>&1 || true
  lspci -vv -s 86:00.0 2>/dev/null | grep -E 'Region 1|LnkSta' || true
} > "$OUT_DIR/driver-state.txt" 2>&1
