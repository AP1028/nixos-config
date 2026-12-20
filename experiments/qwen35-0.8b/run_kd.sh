#!/usr/bin/env bash
set -euo pipefail
mkdir -p /home/tianyixia/training/runs/nvfp4
cd /home/tianyixia/training
# 100M budget: SFT 15.928M + KD 84.072M = 100.000M tokens.
# 795 steps/epoch; 5.278 epochs = 4196 steps.
gpu-bash 'PYTHONPATH=/training/scripts PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True python3 -m torch.distributed.run --standalone --nproc_per_node=2 \
  /training/scripts/train.py --stage kd \
  --model /training/runs/nvfp4/sft \
  --data /training/data/processed/dataset_kd_2k.pt \
  --out /training/runs/nvfp4/kd \
  --epochs 6 --max-steps 4196 --lr 1e-5 --batch-size 1 --grad-accum 8 \
  --precision fp16 --grad-scale 1.0 \
  --ce-weight 0.5 --kd-weight 0.5 --log-every 20' \
  > /home/tianyixia/training/runs/nvfp4/kd.log 2>&1
