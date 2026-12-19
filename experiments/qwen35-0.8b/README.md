# Qwen3.5-0.8B SFT + logit KD demo

This directory contains the experiment scripts used on `nixos-gpu-host`
(2x RTX 2080 Ti 22GB). The training/inference wrapper is installed by
`hosts/nixos-gpu-host/training/default.nix`; data and outputs live under
`/home/tianyixia/training`.

## Planned run

- Teacher: Qwen4-35B-A3B NVFP4 via vLLM (2x2080Ti, 8K context, 10 concurrent
  sequences) for SFT trace generation and teacher-forced top-20 logprobs.
- Student: Qwen3.5-0.8B, full fine-tune in FP32 master weights with FP16/BF16
  autocast on 2x2080Ti.
- Training budget: about 100M tokens total. Public SFT data (Jackrong 7,716 +
  nohurry 2,326) plus approximately 4,000 newly generated teacher traces.
  Stage 1 SFT (1 epoch) and Stage 2 SFT+top-k KD (3 epochs) over the union.
- Benchmark: GSM8K (200), HumanEval (164), Spider agentic SQL (100).

## Important commands

```sh
gpu-train -m torch.distributed.run --standalone --nproc_per_node=2 \
  /training/scripts/train.py --stage sft \
  --data /training/data/processed/dataset_sft.pt \
  --out /training/runs/nvfp4/sft --epochs 1 --precision fp16 --grad-scale 1.0
```

The scripts assume `/training` is the bind-mounted
`/home/tianyixia/training` and `/home/tianyixia/models` is mounted read-only.
`prepare_data.py` creates the tokenized dataset; `capture_teacher.py` caches
top-20 teacher distributions; `merge_teacher.py` creates the KD dataset.
