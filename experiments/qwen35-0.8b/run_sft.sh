#!/usr/bin/env bash
set -euo pipefail
mkdir -p /home/tianyixia/training/runs/nvfp4
cd /home/tianyixia/training
gpu-bash 'PYTHONPATH=/training/scripts PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True python3 -m torch.distributed.run --standalone --nproc_per_node=2 \
  /training/scripts/train.py --stage sft \
  --data /training/data/processed/dataset_sft_2k.pt \
  --out /training/runs/nvfp4/sft \
  --epochs 1 --lr 1e-5 --batch-size 1 --grad-accum 8 \
  --precision fp16 --grad-scale 1.0 \
  --log-every 20' > /home/tianyixia/training/runs/nvfp4/sft.log 2>&1
