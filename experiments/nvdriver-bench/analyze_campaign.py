#!/usr/bin/env python3
"""Summarize the 8-driver matrix outputs into markdown tables and checks."""
import argparse
import json
from pathlib import Path

MODES = [
    ("stock", "stock"),
    ("stock-gpu-unlock", "stock + gpu_unlock"),
    ("nvdriver-p2p-off", "nvdriver P2P off"),
    ("nvdriver-p2p-off-gpu-unlock", "nvdriver P2P off + gpu_unlock"),
    ("nvdriver-p2p-on", "nvdriver P2P on"),
    ("nvdriver-p2p-on-gpu-unlock", "nvdriver P2P on + gpu_unlock"),
    ("stock-p2p", "stock + PCIe P2P"),
    ("stock-p2p-gpu-unlock", "stock + PCIe P2P + gpu_unlock"),
]
LAYOUTS = [
    ("tp2pp1-dflash", "TP2 + dspark"),
    ("tp4pp1-dcp2-dflash", "TP4 + dspark"),
    ("tp2pp2-dflash", "TP2xPP2 + dspark"),
    ("pp4-dflash", "PP4 + dspark"),
]
PROFILES = ["4K/128", "32K/512"]


def load_vllm(root: Path, mode: str, layout: str):
    p = root / f"outputs-{mode}" / f"{layout}.json"
    if not p.exists():
        return None
    try:
        recs = json.loads(p.read_text())
    except Exception as e:
        print(f"WARN bad json {p}: {e}")
        return None
    return {r.get("profile"): r for r in recs if isinstance(r, dict)}


def load_strata(root: Path, mode: str):
    p = root / f"outputs-{mode}" / "strata.json"
    if not p.exists():
        return None
    try:
        recs = json.loads(p.read_text())
    except Exception as e:
        print(f"WARN bad json {p}: {e}")
        return None
    return {r.get("profile"): r for r in recs if isinstance(r, dict)}


def fmt(x, nd=1):
    return "—" if x is None else f"{x:.{nd}f}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default="/home/tianyixia/Projects/local_ai/work/bench-results")
    ap.add_argument("--out", default="/home/tianyixia/Projects/local_ai/work/campaign_report.md")
    args = ap.parse_args()
    root = Path(args.root)
    lines = ["# 8-driver matrix report", ""]
    all_ok = True

    data = {}
    for mode, _ in MODES:
        data[mode] = {}
        for layout, _ in LAYOUTS:
            data[mode][layout] = load_vllm(root, mode, layout)
        data[mode]["strata"] = load_strata(root, mode)

    # vLLM tables
    lines += ["## vLLM deterministic output + single-request timings", ""]
    lines += ["Prompt: identical deterministic prompt per I/O profile; `temperature=0`, `seed=0`, greedy; 4K/128 and 32K/512. Prefill/decode tok/s are from the streaming response.", ""]
    for prof in PROFILES:
        lines += [f"### {prof}", "", "| Driver config | Layout | Prefill tok/s | Decode tok/s | Tokens | Out SHA | Prefix OK |", "|---|---|---:|---:|---:|---|---|"]
        for mode, mlabel in MODES:
            for layout, llabel in LAYOUTS:
                recs = data[mode][layout]
                r = recs.get(prof) if recs else None
                if not r:
                    lines.append(f"| {mlabel} | {llabel} | — | — | — | MISSING | — |")
                    all_ok = False
                    continue
                lines.append(f"| {mlabel} | {llabel} | {fmt(r.get('prefill_tok_s'))} | {fmt(r.get('decode_tok_s'))} | {r.get('completion_tokens')} | {str(r.get('token_sha256',''))[:12]} | {r.get('contains_expected_prefix')} |")
        lines.append("")
        # checks: within layout across modes + globally across all configs
        lines += [f"#### {prof} output validation", ""]
        ref = None
        ref_src = None
        for layout, llabel in LAYOUTS:
            ref_l = None
            ref_l_src = None
            for mode, mlabel in MODES:
                recs = data[mode][layout]
                r = recs.get(prof) if recs else None
                if not r:
                    continue
                tok = r.get("token_ids")
                h = r.get("token_sha256")
                key = (tuple(tok) if isinstance(tok, list) else None, h)
                if ref_l is None:
                    ref_l = key; ref_l_src = f"{mlabel}"
                elif key != ref_l:
                    all_ok = False
                    lines.append(f"- MISMATCH {llabel}: {mlabel} differs from {ref_l_src} (sha {str(h)[:12]} vs {str(ref_l[1])[:12]})")
                if r.get("contains_expected_prefix") is not True or r.get("completion_tokens") != int(prof.split("/")[1]):
                    all_ok = False
                    lines.append(f"- CHECK FAIL {mlabel}/{llabel}: secret={r.get('contains_secret')} tokens={r.get('completion_tokens')}")
                # prompt token uniformity
                if ref is None:
                    ref = (key, r.get("prompt_tokens_actual")); ref_src = f"{mlabel}/{llabel}"
            if ref is not None and ref_l is not None and ref_l != ref[0]:
                all_ok = False
                lines.append(f"- CROSS-LAYOUT MISMATCH {llabel} differs from {ref_src}")
        # prompt token checks
        prompt_cnts = {}
        for mode, mlabel in MODES:
            for layout, llabel in LAYOUTS:
                recs = data[mode][layout]
                r = recs.get(prof) if recs else None
                if r:
                    prompt_cnts.setdefault(r.get("prompt_tokens_actual"), []).append(f"{mlabel}/{llabel}")
        if len(prompt_cnts) > 1:
            all_ok = False
            lines.append(f"- prompt token counts differ: {prompt_cnts}")
        else:
            lines.append(f"- identical prompt token count: {next(iter(prompt_cnts), None)}")
        lines.append(f"- all available configs identical: {sum(1 for mode,_ in MODES for layout,_ in LAYOUTS if (data[mode][layout] or {}).get(prof))}/{len(MODES)*len(LAYOUTS)}")
        lines.append("")

    # Strata tables
    lines += ["## Strata (built-in suffix drafting, 2 I/O profiles x 8 drivers)", "", "Built-in suffix drafting active (`--spec 4`); `enable_thinking: false`, `temperature=0`, `seed=0`; identical deterministic prompts.", ""]
    lines += ["| Driver config | I/O profile | Prefill tok/s | Decode tok/s | Completion tokens | Draft/Accepted | Content chars | Out SHA | Secret |", "|---|---|---:|---:|---:|---|---:|---|---|"]
    for mode, mlabel in MODES:
        recs = data[mode]["strata"]
        for prof in PROFILES:
            r = recs.get(prof) if recs else None
            if not r:
                lines.append(f"| {mlabel} | {prof} | — | — | — | — | — | MISSING | — |")
                all_ok = False
                continue
            lines.append(f"| {mlabel} | {prof} | {fmt(r.get('prefill_tok_s'))} | {fmt(r.get('decode_tok_s'))} | {r.get('completion_tokens')} | {r.get('draft_n')}/{r.get('draft_n_accepted')} | {len(r.get('content','') or '')} | {str(r.get('text_sha256',''))[:12]} | {r.get('contains_secret')} |")
    lines.append("")
    for prof in PROFILES:
        lines.append(f"### Strata {prof} output validation")
        ref = None; ref_src = None
        cnt = 0
        for mode, mlabel in MODES:
            recs = data[mode]["strata"]
            r = recs.get(prof) if recs else None
            if not r:
                continue
            cnt += 1
            key = (r.get("text_sha256"), r.get("content"), r.get("reasoning_content"))
            if ref is None:
                ref = key; ref_src = mlabel
            elif key != ref:
                all_ok = False
                lines.append(f"- MISMATCH {mlabel} differs from {ref_src} (sha {str(key[0])[:12]} vs {str(ref[0])[:12]})")
            if r.get("contains_secret") is not True or r.get("completion_tokens") != int(prof.split("/")[1]):
                all_ok = False
                lines.append(f"- CHECK FAIL {mlabel}/{prof}: secret={r.get('contains_secret')} tokens={r.get('completion_tokens')}")
        lines.append(f"- all available configs identical: {cnt}/{len(MODES)}; prompt tokens: " + ", ".join(f"{m}={((data[m]['strata'] or {}).get(prof) or {}).get('prompt_tokens')}" for m,_ in MODES))
        lines.append("")

    lines += ["## Validation summary", "", f"ALL CHECKS PASSED: **{all_ok}**", ""]
    Path(args.out).write_text("\n".join(lines) + "\n")
    print(f"wrote {args.out}; all_ok={all_ok}")

if __name__ == "__main__":
    main()
