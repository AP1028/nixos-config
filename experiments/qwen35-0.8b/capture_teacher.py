#!/usr/bin/env python3
"""Capture top-k teacher logprobs for every assistant target position.

Uses vLLM's prompt_logprobs completions extension with token-id prompts.
The teacher is the NVFP4 Qwen4-35B-A3B (or later FP8) server on 127.0.0.1:9001.
Each example is cached as one .pt file and the run resumes from the cache.
"""
from __future__ import annotations

import argparse
import json
import os
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

import numpy as np
import torch


def post(base: str, payload, timeout: float = 3600):
    req = urllib.request.Request(
        base + "/completions",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="http://127.0.0.1:9001/v1")
    ap.add_argument("--model", default="qwen4-35b-a3b-moe-scaling")
    ap.add_argument("--data", default="/training/data/processed/dataset_sft.pt")
    ap.add_argument("--cache", default="/training/data/processed/teacher_cache")
    ap.add_argument("--concurrency", type=int, default=4)
    ap.add_argument("--top-k", type=int, default=20)
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()

    cache = Path(args.cache)
    cache.mkdir(parents=True, exist_ok=True)
    data = torch.load(args.data, weights_only=False)
    if args.limit:
        data = data[: args.limit]
    todo = [x for x in data if not (cache / (x["id"] + ".pt")).exists()]
    print(f"examples={len(data)} todo={len(todo)} cache={cache}", flush=True)

    def one(ex):
        ids = ex["input_ids"]
        P = int(ex["prompt_len"])
        payload = {
            "model": args.model,
            "prompt": ids,
            "max_tokens": 1,
            "temperature": 0.0,
            "prompt_logprobs": args.top_k,
            "add_special_tokens": False,
            "echo": False,
        }
        t0 = time.time()
        resp = post(args.base, payload)
        plp = resp["choices"][0]["prompt_logprobs"]
        if plp is None or len(plp) != len(ids):
            raise RuntimeError(f"prompt_logprobs length mismatch: {None if plp is None else len(plp)} vs {len(ids)}")
        A = len(ids) - P
        tids = np.zeros((A, args.top_k), dtype=np.int32)
        tlp = np.full((A, args.top_k), -100.0, dtype=np.float32)
        tail = np.zeros(A, dtype=np.float32)
        lens = np.zeros(A, dtype=np.int32)
        for j, t in enumerate(range(P, len(ids))):
            d = plp[t]
            if not d:
                continue
            # dict is keyed by token id; logprob is raw (not renormalised top-k)
            items = list(d.items())[: args.top_k]
            for k, (tid, lp) in enumerate(items):
                tids[j, k] = int(tid)
                tlp[j, k] = float(lp["logprob"])
            lens[j] = len(items)
            q = np.exp(tlp[j, : len(items)].astype(np.float64))
            tail[j] = max(0.0, 1.0 - float(q.sum()))
        out = {
            "id": ex["id"],
            "teacher_ids": torch.from_numpy(tids),
            "teacher_lp": torch.from_numpy(tlp.astype(np.float16)),
            "tail": torch.from_numpy(tail.astype(np.float16)),
            "lens": torch.from_numpy(lens),
            "elapsed_s": time.time() - t0,
        }
        torch.save(out, cache / (ex["id"] + ".pt"))
        return out["id"], out["elapsed_s"]

    failures = []
    t_start = time.time()
    with ThreadPoolExecutor(max_workers=args.concurrency) as ex:
        futs = {ex.submit(one, item): item for item in todo}
        for n, fut in enumerate(as_completed(futs), 1):
            item = futs[fut]
            try:
                eid, dt = fut.result()
            except Exception as e:
                failures.append((item["id"], f"{type(e).__name__}: {e}"))
                print("ERROR", item["id"], failures[-1][1], flush=True)
            if n % 20 == 0 or n == len(todo):
                print(
                    f"completed {n}/{len(todo)} failures={len(failures)} elapsed={time.time()-t_start:.1f}s",
                    flush=True,
                )
    print(f"done failures={len(failures)}", flush=True)
    if failures:
        print(json.dumps(failures[:20], indent=2), flush=True)


if __name__ == "__main__":
    main()
