#!/usr/bin/env python3
"""Deterministic output check for vLLM Qwen4 completions profiles."""
import argparse
import hashlib
import json
import time
from pathlib import Path

import requests
from transformers import AutoTokenizer

PREFIX = (
    "Deterministic inference check. The secret code is BLUE-OTTER-7391.\n"
)
SUFFIX = (
    "\nEnd of filler. Continue the count from 11 to 1000 with single spaces "
    "between integers and no other text or punctuation.\n"
    "Output:\nBLUE-OTTER-7391\n1 2 3 4 5 6 7 8 9 10 "
)


def build_prompt(tokenizer, target_tokens: int) -> str:
    prefix_ids = tokenizer.encode(PREFIX, add_special_tokens=False)
    suffix_ids = tokenizer.encode(SUFFIX, add_special_tokens=False)
    filler_tokens = max(1, target_tokens - len(prefix_ids) - len(suffix_ids))
    prompt = PREFIX + (" the" * filler_tokens) + SUFFIX
    ids = tokenizer.encode(prompt, add_special_tokens=False)
    if len(ids) > target_tokens:
        ids = ids[:target_tokens]
        prompt = tokenizer.decode(ids, skip_special_tokens=False)
    return prompt


def run_profile(args, tokenizer, prompt_tokens: int, gen_tokens: int) -> dict:
    prompt = build_prompt(tokenizer, prompt_tokens)
    prompt_ids = tokenizer.encode(prompt, add_special_tokens=False)
    payload = {
        "model": args.served_name,
        "prompt": prompt,
        "max_tokens": gen_tokens,
        "temperature": 0.0,
        "top_p": 1.0,
        "seed": 0,
        "ignore_eos": True,
        "return_token_ids": True,
        "add_special_tokens": False,
        "stream": True,
    }
    start = time.perf_counter()
    first = None
    last_token = None
    first_batch = 0
    text_parts = []
    token_ids = []
    with requests.post(
        f"{args.base_url.rstrip('/')}/completions",
        json=payload,
        stream=True,
        timeout=(30, args.timeout),
    ) as resp:
        resp.raise_for_status()
        for raw in resp.iter_lines(decode_unicode=True):
            if not raw or not raw.startswith("data: "):
                continue
            data = raw[6:]
            if data == "[DONE]":
                break
            obj = json.loads(data)
            choice = (obj.get("choices") or [{}])[0]
            ids = choice.get("token_ids")
            if isinstance(ids, list):
                if ids and first_batch == 0:
                    first_batch = len(ids)
                if ids:
                    now = time.perf_counter()
                    if first is None:
                        first = now
                    last_token = now
                    token_ids.extend(ids)
            text = choice.get("text")
            if isinstance(text, str) and text:
                if first is None:
                    first = time.perf_counter()
                text_parts.append(text)
    elapsed = time.perf_counter() - start
    text = "".join(text_parts)
    if not token_ids:
        token_ids = tokenizer.encode(text, add_special_tokens=False)
    text_s = text[:500]
    ttft = None if first is None else first - start
    token_delivery = (
        None
        if first is None or last_token is None
        else max(last_token - first, 0.0)
    )
    delivered_after_first = len(token_ids) - first_batch
    decode_s = None
    decode_tok_s = None
    if first_batch > 0 and token_delivery and token_delivery > 0 and delivered_after_first > 0:
        decode_s = token_delivery
        decode_tok_s = delivered_after_first / decode_s
    elif ttft is not None:
        decode_s = max(elapsed - ttft, 1e-9)
        decode_tok_s = len(token_ids) / decode_s
    return {
        "profile": f"{prompt_tokens//1024}K/{gen_tokens}",
        "prompt_tokens_actual": len(prompt_ids),
        "completion_tokens": len(token_ids),
        "elapsed_s": round(elapsed, 3),
        "ttft_s": None if ttft is None else round(ttft, 4),
        "prefill_tok_s": (
            None
            if ttft is None or ttft <= 0
            else round(len(prompt_ids) / ttft, 2)
        ),
        "decode_s": None if decode_s is None else round(decode_s, 4),
        "decode_tok_s": None if decode_tok_s is None else round(decode_tok_s, 2),
        "first_token_batch_size": first_batch,
        "token_ids": token_ids,
        "token_sha256": hashlib.sha256(
            json.dumps(token_ids, separators=(",", ":")).encode()
        ).hexdigest(),
        "text_prefix": text_s,
        "contains_secret": "BLUE-OTTER-7391" in text,
        "contains_expected_prefix": bool(text.lstrip().startswith("11 12")),
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-dir", required=True)
    parser.add_argument("--served-name", required=True)
    parser.add_argument("--base-url", default="http://127.0.0.1:9001/v1")
    parser.add_argument("--out", required=True)
    parser.add_argument("--timeout", type=float, default=600.0)
    parser.add_argument(
        "--profiles",
        default="4096:128,32768:512",
        help="comma list prompt-tokens:gen-tokens",
    )
    args = parser.parse_args()
    tokenizer = AutoTokenizer.from_pretrained(args.model_dir, trust_remote_code=True)
    records = []
    for spec in args.profiles.split(","):
        if not spec.strip():
            continue
        prompt_tokens, gen_tokens = (int(x) for x in spec.split(":"))
        records.append(run_profile(args, tokenizer, prompt_tokens, gen_tokens))
    Path(args.out).write_text(json.dumps(records, indent=2) + "\n")
    for rec in records:
        print(
            rec["profile"],
            "completion_tokens=", rec["completion_tokens"],
            "prefix_ok=", rec.get("contains_expected_prefix"),
            "secret_in_generated=", rec["contains_secret"],
            "sha=", rec["token_sha256"][:16],
        )


if __name__ == "__main__":
    main()
