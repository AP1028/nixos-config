#!/usr/bin/env python3
"""Summarise one or more mode-* benchmark result directories.

vLLM helper output is a stream of pretty-printed JSON objects, so parse each
file with JSONDecoder.raw_decode rather than line-by-line.
"""
import argparse
import glob
import json
import os
import re
import statistics


def json_stream(path):
    data = open(path, encoding="utf-8", errors="replace").read()
    dec = json.JSONDecoder()
    out = []
    i = 0
    while i < len(data):
        while i < len(data) and data[i].isspace():
            i += 1
        if i >= len(data):
            break
        try:
            obj, i = dec.raw_decode(data, i)
        except Exception as exc:  # noqa: BLE001
            print(f"WARN {path}: parse stopped at {i}: {exc}")
            break
        out.append(obj)
    return out


def mean(vals):
    return sum(vals) / len(vals) if vals else None


def parse_vllm(path, keylog_path):
    records = json_stream(path)
    four = [r for r in records if str(r.get("label", "")).startswith("4K-128-")]
    long = [r for r in records if str(r.get("label", "")).startswith("32K-512")]
    keylog = ""
    if os.path.exists(keylog_path):
        keylog = open(keylog_path, encoding="utf-8", errors="replace").read()
    kv = re.search(r"GPU KV cache size: ([0-9,]+) tokens", keylog)
    conc = re.search(r"Maximum concurrency for 262,144 tokens per request: ([0-9.]+)x", keylog)
    res = {
        "records": len(records),
        "kv_tokens": int(kv.group(1).replace(",", "")) if kv else None,
        "max_concurrency": float(conc.group(1)) if conc else None,
    }
    for name, group in (("4k128", four), ("32k512", long)):
        if group:
            res[name] = {
                "prefill_tok_s_mean": mean([r.get("prefill_tok_s") for r in group if r.get("prefill_tok_s") is not None]),
                "prefill_tok_s_values": [r.get("prefill_tok_s") for r in group],
                "decode_tok_s_mean": mean([r.get("decode_tok_s") for r in group if r.get("decode_tok_s") is not None]),
                "decode_tok_s_values": [r.get("decode_tok_s") for r in group],
            }
    return res


def parse_mode(mode_dir):
    out = {"dir": mode_dir}
    vllm = {}
    for f in sorted(glob.glob(os.path.join(mode_dir, "vllm-*.jsonl"))):
        label = os.path.basename(f)[5:-6]
        keylog = os.path.join(mode_dir, f"vllm-{label}-keylog.txt")
        if os.path.getsize(f) == 0:
            vllm[label] = {"records": 0, "failed": True}
        else:
            vllm[label] = parse_vllm(f, keylog)
    out["vllm"] = vllm

    gpu = {}
    for name in ("gpu_bench.log", "gpu_bench.json"):
        p = os.path.join(mode_dir, name)
        if os.path.exists(p):
            try:
                gpu = json.load(open(p, encoding="utf-8", errors="replace"))
                break
            except Exception:  # noqa: BLE001
                continue
    out["gpu"] = {
        "devices": gpu.get("devices", []),
        "peer_access": gpu.get("peer_access", {}),
        "torch_copy_gbps": {k: round(v.get("bandwidth_gbps", -1), 2) for k, v in (gpu.get("torch_copy_gbps") or {}).items()},
        "peer_copy_gbps": {k: round(v.get("bandwidth_gbps", -1), 2) for k, v in (gpu.get("peer_copy_gbps") or {}).items()},
        "fp16_gemm_tflops": gpu.get("fp16_gemm_tflops", {}),
        "fp32_gemm_tflops": gpu.get("fp32_gemm_tflops", {}),
    }

    nccl = {}
    p = os.path.join(mode_dir, "nccl_bench.json")
    if os.path.exists(p):
        try:
            for c in json.load(open(p, encoding="utf-8", errors="replace")):
                nccl[",".join(map(str, c["devices"]))] = c
        except Exception as exc:  # noqa: BLE001
            nccl["error"] = str(exc)
    out["nccl"] = nccl

    strata = {}
    for name in ("strata.json", "strata-bench.log"):
        p = os.path.join(mode_dir, name)
        if os.path.exists(p):
            try:
                raw = open(p, encoding="utf-8", errors="replace").read()
                idx = raw.find("{")
                if idx >= 0:
                    strata = json.loads(raw[idx:])
                break
            except Exception:  # noqa: BLE001
                continue
    out["strata"] = strata
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dirs", nargs="+")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()
    result = [parse_mode(d) for d in args.dirs]
    if args.json:
        print(json.dumps(result, indent=2))
        return
    for m in result:
        print(f"=== {m['dir']} ===")
        for label, v in m["vllm"].items():
            if v.get("failed"):
                print(f"vLLM {label}: FAILED/empty")
                continue
            four = v.get("4k128", {})
            long = v.get("32k512", {})
            print(
                f"vLLM {label}: KV={v.get('kv_tokens')} conc={v.get('max_concurrency')} "
                f"4K/128 P={four.get('prefill_tok_s_mean')} D={four.get('decode_tok_s_mean')} "
                f"32K/512 P={long.get('prefill_tok_s_mean')} D={long.get('decode_tok_s_mean')}"
            )
        g = m["gpu"]
        if g.get("devices"):
            print("GPU:", ", ".join(f"{d.get('index')}:{d.get('name')} cc={d.get('cc')}" for d in g["devices"]))
            print("GPU fp16 TFLOPS:", g.get("fp16_gemm_tflops"))
            print("GPU fp32 TFLOPS:", g.get("fp32_gemm_tflops"))
            print("GPU torch copy GB/s:", g.get("torch_copy_gbps"))
        for k, c in m["nccl"].items():
            if k == "error":
                continue
            r = c.get("results", {})
            print(f"NCCL {k}:", {sz: (round(val["bus_bw_gbps"], 2), val["correct"]) for sz, val in r.items()})
        s = m.get("strata", {})
        if s:
            print("Strata:", s.get("summary") or {k: s.get(k) for k in ("model", "records") if k in s})


if __name__ == "__main__":
    main()
