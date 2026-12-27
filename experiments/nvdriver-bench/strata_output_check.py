#!/usr/bin/env python3
"""Deterministic Strata output check + throughput over three input/output profiles."""
import argparse
import hashlib
import json
import time
import urllib.request
from pathlib import Path

PREFIX = (
    "Deterministic inference check. The secret code is BLUE-OTTER-7391.\n"
)
SUFFIX = (
    "\nEnd of filler. Continue the count from 11 to 1000 with single spaces "
    "between integers and no other text or punctuation.\n"
    "Output:\nBLUE-OTTER-7391\n1 2 3 4 5 6 7 8 9 10 "
)


def one_request(base_url, key, model, prompt_tokens, gen_tokens, timeout):
    filler = max(1, int(prompt_tokens) - 64)
    prompt = PREFIX + (" the" * filler) + SUFFIX
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": int(gen_tokens),
        "temperature": 0,
        "seed": 0,
        "stream": False,
        "chat_template_kwargs": {"enable_thinking": False},
    }
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/chat/completions",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"},
    )
    start = time.perf_counter()
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        body = json.load(resp)
    wall = time.perf_counter() - start
    choice = (body.get("choices") or [{}])[0]
    message = choice.get("message") or {}
    content = message.get("content", "")
    if not isinstance(content, str):
        content = json.dumps(content)
    reasoning = message.get("reasoning_content", "")
    if not isinstance(reasoning, str):
        reasoning = json.dumps(reasoning)
    text = content
    output_hash = hashlib.sha256(
        json.dumps([reasoning, content], ensure_ascii=False).encode()
    ).hexdigest()
    timings = body.get("timings") or {}
    usage = body.get("usage") or {}
    prompt_n = usage.get("prompt_tokens", timings.get("prompt_n"))
    comp_n = usage.get("completion_tokens", timings.get("predicted_n"))
    prefill = timings.get("prompt_per_second")
    if prefill is None and timings.get("prompt_ms"):
        prefill = (prompt_n or 0) / (timings["prompt_ms"] / 1000.0)
    decode = timings.get("predicted_per_second")
    if decode is None and timings.get("predicted_ms"):
        decode = (comp_n or 0) / (timings["predicted_ms"] / 1000.0)
    return {
        "profile": f"{int(prompt_tokens)//1024}K/{int(gen_tokens)}",
        "requested_prompt_tokens": int(prompt_tokens),
        "requested_completion_tokens": int(gen_tokens),
        "prompt_tokens": prompt_n,
        "completion_tokens": comp_n,
        "finish_reason": choice.get("finish_reason"),
        "wall_s": round(wall, 3),
        "prefill_tok_s": prefill,
        "decode_tok_s": decode,
        "text": text,
        "content": content,
        "reasoning_content": reasoning,
        "text_sha256": output_hash,
        "contains_secret": (
            "BLUE-OTTER-7391" in content or "BLUE-OTTER-7391" in reasoning
        ),
        "contains_expected_prefix": content.lstrip().startswith("11 12"),
        "text_prefix": content[:500],
        "reasoning_prefix": reasoning[:500],
        "timings": timings,
        "usage": usage,
        "cache_n": timings.get("cache_n"),
        "draft_n": timings.get("draft_n"),
        "draft_n_accepted": timings.get("draft_n_accepted"),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8080/v1")
    ap.add_argument("--key-file", default="/home/tianyixia/models/strata-api-key")
    ap.add_argument("--model", default="qwen3.8-flash-next-nvfp4-nvfp4")
    ap.add_argument("--out", required=True)
    ap.add_argument("--profiles", default="4096:128,32768:512")
    ap.add_argument("--timeout", type=float, default=900.0)
    args = ap.parse_args()
    key = Path(args.key_file).read_text().strip()
    records = []
    for spec in args.profiles.split(","):
        if not spec.strip():
            continue
        p, g = (int(x) for x in spec.split(":"))
        rec = one_request(args.base_url, key, args.model, p, g, args.timeout)
        records.append(rec)
        print(
            rec["profile"],
            "prompt=", rec["prompt_tokens"], "completion=", rec["completion_tokens"],
            "prefill=", rec["prefill_tok_s"], "decode=", rec["decode_tok_s"],
            "secret=", rec["contains_secret"], "sha=", rec["text_sha256"][:16],
            flush=True,
        )
    Path(args.out).write_text(json.dumps(records, indent=2) + "\n")


if __name__ == "__main__":
    main()
