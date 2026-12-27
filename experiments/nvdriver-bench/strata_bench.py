#!/usr/bin/env python3
"""Benchmark the Strata OpenAI-compatible endpoint with cold prompts.

Uses only the Python standard library so it can run on the GPU host directly.
"""
import argparse
import json
import secrets
import statistics
import sys
import time
import urllib.request


def one_request(base_url, key, model, prompt_tokens, gen_tokens, label, timeout):
    nonce = secrets.token_hex(8)
    filler_tokens = max(1, int(prompt_tokens) - 32)
    prompt = (
        f"Benchmark nonce {nonce}. Ignore the filler and follow the final instruction.\n"
        + " the" * filler_tokens
        + "\nFollow the final instruction: reply with exactly PROFILE_OK"
    )
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": int(gen_tokens),
        "temperature": 0,
        "stream": False,
    }
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/chat/completions",
        data=json.dumps(payload).encode(),
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {key}",
        },
    )
    start = time.perf_counter()
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        body = json.load(resp)
    wall = time.perf_counter() - start
    timings = body.get("timings") or {}
    usage = body.get("usage") or {}
    choices = body.get("choices") or [{}]
    prompt_n = usage.get("prompt_tokens", timings.get("prompt_n"))
    completion_n = usage.get("completion_tokens", timings.get("predicted_n"))
    prefill_tok_s = timings.get("prompt_per_second")
    if prefill_tok_s is None and timings.get("prompt_ms"):
        prefill_tok_s = (prompt_n or 0) / (timings["prompt_ms"] / 1000.0)
    decode_tok_s = timings.get("predicted_per_second")
    if decode_tok_s is None and timings.get("predicted_ms"):
        decode_tok_s = (completion_n or 0) / (timings["predicted_ms"] / 1000.0)
    return {
        "label": label,
        "requested_prompt_tokens": int(prompt_tokens),
        "requested_gen_tokens": int(gen_tokens),
        "prompt_tokens": prompt_n,
        "completion_tokens": completion_n,
        "finish_reason": choices[0].get("finish_reason") if choices else None,
        "wall_s": wall,
        "prefill_tok_s": prefill_tok_s,
        "decode_tok_s": decode_tok_s,
        "cache_n": timings.get("cache_n"),
        "draft_n": timings.get("draft_n"),
        "draft_n_accepted": timings.get("draft_n_accepted"),
        "timings": timings,
        "usage": usage,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8080/v1")
    ap.add_argument("--key-file", default="/home/tianyixia/models/strata-api-key")
    ap.add_argument("--model", default="qwen3.8-flash-next-nvfp4-nvfp4")
    ap.add_argument("--out", required=True)
    ap.add_argument("--timeout", type=float, default=900.0)
    ap.add_argument("--skip-32k", action="store_true")
    args = ap.parse_args()

    with open(args.key_file, encoding="utf-8") as fh:
        key = fh.read().strip()

    records = []
    print("Strata warmup 4K/128...", flush=True)
    warm = one_request(args.base_url, key, args.model, 4096, 128, "warmup", args.timeout)
    print(
        f"  warmup prompt={warm['prompt_tokens']} prefill={warm['prefill_tok_s']} decode={warm['decode_tok_s']}",
        flush=True,
    )
    for i in range(1, 4):
        rec = one_request(args.base_url, key, args.model, 4096, 128, f"4k-128-{i}", args.timeout)
        records.append(rec)
        print(
            f"  4K/128 run {i}: prompt={rec['prompt_tokens']} prefill={rec['prefill_tok_s']} "
            f"decode={rec['decode_tok_s']} cache_n={rec['cache_n']}",
            flush=True,
        )
    if not args.skip_32k:
        rec = one_request(args.base_url, key, args.model, 32768, 512, "32k-512", args.timeout)
        records.append(rec)
        print(
            f"  32K/512: prompt={rec['prompt_tokens']} prefill={rec['prefill_tok_s']} "
            f"decode={rec['decode_tok_s']} cache_n={rec['cache_n']}",
            flush=True,
        )

    four = [r for r in records if r["label"].startswith("4k-128-")]
    summary = {
        "prefill_mean_4k": statistics.mean(r["prefill_tok_s"] for r in four) if four else None,
        "prefill_median_4k": statistics.median(r["prefill_tok_s"] for r in four) if four else None,
        "decode_mean_4k": statistics.mean(r["decode_tok_s"] for r in four) if four else None,
        "decode_median_4k": statistics.median(r["decode_tok_s"] for r in four) if four else None,
    }
    for r in records:
        if r["label"] == "32k-512":
            summary["prefill_32k"] = r["prefill_tok_s"]
            summary["decode_32k"] = r["decode_tok_s"]
    out = {"base_url": args.base_url, "model": args.model, "records": records, "summary": summary}
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(out, fh, indent=2)
    print(json.dumps(summary, indent=2), flush=True)
    print(f"Saved: {args.out}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # noqa: BLE001
        print(f"strata_bench failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        raise
