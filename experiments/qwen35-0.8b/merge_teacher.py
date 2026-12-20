#!/usr/bin/env python3
"""Merge teacher top-k caches into a KD training dataset."""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import torch


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="/training/data/processed/dataset_sft.pt")
    ap.add_argument("--cache", default="/training/data/processed/teacher_cache")
    ap.add_argument("--out", default="/training/data/processed/dataset_kd.pt")
    args = ap.parse_args()

    cache = Path(args.cache)
    data = torch.load(args.data, weights_only=False)
    out = []
    missing = []
    for ex in data:
        p = cache / (ex["id"] + ".pt")
        if not p.exists():
            missing.append(ex["id"])
            continue
        t = torch.load(p, weights_only=False)
        row = dict(ex)
        A = int(ex["assistant_len"])
        if t["teacher_ids"].shape[0] != A:
            missing.append(ex["id"] + ":teacher_mismatch")
            continue
        row["teacher_ids"] = t["teacher_ids"][:A]
        row["teacher_lp"] = t["teacher_lp"][:A]
        row["tail"] = t["tail"][:A]
        out.append(row)
    torch.save(out, args.out)
    meta = {
        "examples": len(out),
        "missing": len(missing),
        "total_tokens": sum(len(x["input_ids"]) for x in out),
        "assistant_tokens": sum(x["assistant_len"] for x in out),
        "K": int(out[0]["teacher_ids"].shape[1]) if out else 0,
    }
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    (Path(args.out).parent / "dataset_kd_meta.json").write_text(json.dumps(meta, indent=2))
    print(json.dumps(meta, indent=2), flush=True)
    if missing:
        print("missing:", missing[:10], flush=True)


if __name__ == "__main__":
    main()
