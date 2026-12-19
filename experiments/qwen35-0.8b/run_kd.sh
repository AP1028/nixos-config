#!/usr/bin/env bash
set -euo pipefail
mkdir -p /home/tianyixia/training/runs/nvfp4
cd /home/tianyixia/training
# 100M budget: SFT 21.815M + KD 78.156M = 99.971M tokens.
# 796 steps/epoch; 3.58 epochs = 2850 steps.
gpu-train -m torch.distributed.run --standalone --nproc_per_node=2 \
  /training/scripts/train.py --stage kd \
  --model /training/runs/nvfp4/sft \
  --data /training/data/processed/dataset_kd.pt \
  --out /training/runs/nvfp4/kd \
  --epochs 4 --max-steps 2850 --lr 1e-5 --batch-size 1 --grad-accum 8 \
  --precision fp16 --grad-scale 1.0 --no-grad-checkpoint \
  --ce-weight 0.5 --kd-weight 0.5 --log-every 20 \
  > /home/tianyixia/training/runs/nvfp4/kd.log 2>&1
