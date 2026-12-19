#!/bin/bash
set -e
while [ ! -f /home/tianyixia/training/data/generated/gen.done ]; do sleep 20; done
code=$(cat /home/tianyixia/training/data/generated/gen.done)
if [ "$code" != "0" ]; then echo "generation failed: $code"; exit 1; fi
echo "generation done; preparing data"
gpu-train /training/scripts/prepare_data.py --max-len 8190 --out /training/data/processed/dataset_sft.pt > /home/tianyixia/training/data/processed/prep2.log 2>&1
echo "prepared; capturing teacher"
gpu-train /training/scripts/capture_teacher.py --data /training/data/processed/dataset_sft.pt --cache /training/data/processed/teacher_cache --concurrency 4 --top-k 20 > /home/tianyixia/training/data/processed/capture.log 2>&1
echo "capture done; merging"
gpu-train /training/scripts/merge_teacher.py --data /training/data/processed/dataset_sft.pt --cache /training/data/processed/teacher_cache --out /training/data/processed/dataset_kd.pt > /home/tianyixia/training/data/processed/merge.log 2>&1
echo "merge done"
