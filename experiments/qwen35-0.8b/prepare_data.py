#!/usr/bin/env python3
"""Tokenize public SFT data and generated teacher traces for Qwen3.5-0.8B.

Output: /training/data/processed/dataset_sft.pt, a list of dicts:
  input_ids   : list[int]  (full chat-template sequence)
  prompt_len  : int        (number of prompt tokens; the rest are assistant)
  id, source, has_think
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import torch
from transformers import AutoTokenizer

DATA = Path("/training/data")


def read_jsonl(path: Path):
    with path.open() as f:
        for line in f:
            line = line.strip()
            if line:
                yield json.loads(line)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="/home/tianyixia/models/Qwen3.5-0.8B")
    ap.add_argument("--max-len", type=int, default=8192)
    ap.add_argument("--out", default="/training/data/processed/dataset_sft.pt")
    args = ap.parse_args()

    tok = AutoTokenizer.from_pretrained(args.model)
    examples = []

    # Public datasets
    jack = DATA / "jackrong-deepseekv4-8000x/train.jsonl"
    for r in read_jsonl(jack):
        prompt = r["input"]
        assistant = r["output"]
        examples.append((r.get("id", "jack"), "jackrong", prompt, assistant))

    noh = DATA / "nohurry-opus46/distilled_corpus_400k_with_cot-filtered.jsonl"
    for r in read_jsonl(noh):
        reasoning = (r.get("thinking") or "").strip()
        solution = (r.get("solution") or "").strip()
        assistant = (
            "<think>\n" + reasoning + "\n</think>\n\n" + solution
            if reasoning
            else solution
        )
        examples.append((r.get("id", "nohurry"), "nohurry", r["problem"], assistant))

    # Generated teacher traces
    gen = DATA / "generated/outputs.jsonl"
    gen_count = 0
    if gen.exists():
        for r in read_jsonl(gen):
            if "error" in r:
                continue
            assistant = r.get("assistant")
            if not assistant:
                reasoning = r.get("reasoning")
                content = r.get("content") or ""
                parts = []
                if reasoning:
                    parts.append("<think>\n" + reasoning.strip() + "\n</think>")
                if content:
                    parts.append(content.strip())
                assistant = "\n\n".join(parts).strip()
            if assistant:
                examples.append((r["id"], "generated", r["prompt"], assistant))
                gen_count += 1

    out = []
    skipped = 0
    for eid, source, prompt, assistant in examples:
        has_think = "</think>" in assistant or assistant.lstrip().startswith("<think>")
        messages = [
            {"role": "user", "content": prompt},
            {"role": "assistant", "content": assistant},
        ]
        full_text = tok.apply_chat_template(messages, tokenize=False, add_generation_prompt=False)
        prompt_text = tok.apply_chat_template(
            [{"role": "user", "content": prompt}],
            tokenize=False,
            add_generation_prompt=True,
            enable_thinking=has_think,
        )
        full_ids = tok(full_text, add_special_tokens=False)["input_ids"]
        prompt_ids = tok(prompt_text, add_special_tokens=False)["input_ids"]
        if full_ids[: len(prompt_ids)] != prompt_ids:
            # Fall back: locate the assistant marker; this should be rare.
            marker = "<|im_start|>assistant\n"
            fs = full_text.find(marker)
            ps = prompt_text.find(marker)
            if fs < 0 or ps < 0:
                skipped += 1
                continue
            # Tokenize prefix through the marker.
            full_ids = tok(full_text, add_special_tokens=False)["input_ids"]
            prompt_ids = tok(prompt_text, add_special_tokens=False)["input_ids"]
            if full_ids[: len(prompt_ids)] != prompt_ids:
                skipped += 1
                continue
        P = len(prompt_ids)
        if P >= len(full_ids):
            skipped += 1
            continue
        if len(full_ids) > args.max_len:
            full_ids = full_ids[: args.max_len]
        if P >= len(full_ids):
            skipped += 1
            continue
        out.append(
            {
                "id": eid,
                "source": source,
                "input_ids": full_ids,
                "prompt_len": P,
                "has_think": has_think,
                "assistant_len": len(full_ids) - P,
            }
        )
        if len(out) % 2000 == 0:
            print(f"tokenized {len(out)}", flush=True)

    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    torch.save(out, args.out)
    total = sum(len(x["input_ids"]) for x in out)
    asst = sum(x["assistant_len"] for x in out)
    counts = {}
    for x in out:
        counts[x["source"]] = counts.get(x["source"], 0) + 1
    print(
        json.dumps(
            {
                "examples": len(out),
                "skipped": skipped,
                "generated": gen_count,
                "counts": counts,
                "total_tokens": total,
                "assistant_tokens": asst,
                "max_len": max((len(x["input_ids"]) for x in out), default=0),
            },
            indent=2,
        ),
        flush=True,
    )
    meta = {
        "examples": len(out),
        "skipped": skipped,
        "generated": gen_count,
        "counts": counts,
        "total_tokens": total,
        "assistant_tokens": asst,
        "max_len": max((len(x["input_ids"]) for x in out), default=0),
        "max_len_limit": args.max_len,
    }
    (Path(args.out).parent / "dataset_sft_meta.json").write_text(json.dumps(meta, indent=2))


if __name__ == "__main__":
    main()
