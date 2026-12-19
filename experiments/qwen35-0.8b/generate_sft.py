#!/usr/bin/env python3
"""Generate SFT traces from the Qwen4-35B-A3B teacher through vLLM.

The teacher is expected to be running on 127.0.0.1:9001 with the
qwen4-35b-a3b-moe-scaling profile (8K context, 10 concurrent sequences).
The script uses 10 concurrent HTTP requests and resumes from an existing
outputs.jsonl.
"""
from __future__ import annotations

import argparse
import json
import os
import random
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

DATA = Path("/training/data")
PUBLIC = [
    ("jackrong", DATA / "jackrong-deepseekv4-8000x/train.jsonl", "input"),
    ("nohurry", DATA / "nohurry-opus46/distilled_corpus_400k_with_cot-filtered.jsonl", "problem"),
]


def read_jsonl(path: Path):
    with path.open() as f:
        for line in f:
            line = line.strip()
            if line:
                yield json.loads(line)


def make_prompts(n_new: int, seed: int):
    prompts = []
    for source, path, field in PUBLIC:
        rows = list(read_jsonl(path))
        if source == "nohurry":
            rows = list(rows)
        prompts.extend((source, r[field]) for r in rows)
    rng = random.Random(seed)
    rng.shuffle(prompts)
    # Make sure all nohurry prompts are included; fill the rest from jackrong.
    nohurry = [p for p in prompts if p[0] == "nohurry"]
    jackrong = [p for p in prompts if p[0] == "jackrong"]
    selected = nohurry[:n_new]
    if len(selected) < n_new:
        selected += jackrong[: n_new - len(selected)]
    selected = selected[:n_new]
    return [{"id": f"{s}-{i:05d}", "source": s, "prompt": p} for i, (s, p) in enumerate(selected)]


def post_chat(base: str, model: str, prompt: str, max_tokens: int, temperature: float):
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": temperature,
        "top_p": 0.95,
        "chat_template_kwargs": {"enable_thinking": True},
    }
    req = urllib.request.Request(
        base + "/chat/completions",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=2400) as r:
        return json.loads(r.read().decode())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="http://127.0.0.1:9001/v1")
    ap.add_argument("--model", default="qwen4-35b-a3b-moe-scaling")
    ap.add_argument("--n", type=int, default=5000)
    ap.add_argument("--out-dir", default="/training/data/generated")
    ap.add_argument("--max-tokens", type=int, default=4096)
    ap.add_argument("--temperature", type=float, default=0.6)
    ap.add_argument("--concurrency", type=int, default=10)
    ap.add_argument("--seed", type=int, default=1234)
    args = ap.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    prompts = make_prompts(args.n, args.seed)
    (out_dir / "prompts.jsonl").write_text(
        "".join(json.dumps(p, ensure_ascii=False) + "\n" for p in prompts)
    )
    done = set()
    out_path = out_dir / "outputs.jsonl"
    if out_path.exists():
        for row in read_jsonl(out_path):
            done.add(row["id"])
    todo = [p for p in prompts if p["id"] not in done]
    print(f"prompts={len(prompts)} already_done={len(done)} todo={len(todo)}", flush=True)

    lock = threading.Lock()
    out_f = out_path.open("a")
    failures = []

    def one(item):
        t0 = time.time()
        try:
            resp = post_chat(args.base, args.model, item["prompt"], args.max_tokens, args.temperature)
            ch = resp["choices"][0]
            msg = ch["message"]
            reasoning = msg.get("reasoning")
            content = msg.get("content") or ""
            parts = []
            if reasoning:
                parts.append("<think>\n" + reasoning.strip() + "\n</think>")
            if content:
                parts.append(content.strip())
            assistant = "\n\n".join(parts).strip()
            return {
                "id": item["id"],
                "source": item["source"],
                "prompt": item["prompt"],
                "reasoning": reasoning,
                "content": content,
                "assistant": assistant,
                "finish_reason": ch.get("finish_reason"),
                "usage": resp.get("usage"),
                "elapsed_s": time.time() - t0,
            }
        except Exception as e:
            return {"id": item["id"], "source": item["source"], "prompt": item["prompt"], "error": f"{type(e).__name__}: {e}"}

    with ThreadPoolExecutor(max_workers=args.concurrency) as ex:
        futs = {ex.submit(one, item): item for item in todo}
        for n, fut in enumerate(as_completed(futs), 1):
            row = fut.result()
            with lock:
                if "error" in row:
                    failures.append(row)
                    print("ERROR", row["id"], row["error"], flush=True)
                else:
                    out_f.write(json.dumps(row, ensure_ascii=False) + "\n")
                    out_f.flush()
            if n % 25 == 0 or n == len(todo):
                print(f"completed {n}/{len(todo)} failures={len(failures)}", flush=True)
    out_f.close()
    print(f"done; failures={len(failures)}", flush=True)


if __name__ == "__main__":
    main()
