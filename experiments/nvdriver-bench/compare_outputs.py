#!/usr/bin/env python3
"""Compare deterministic output-check JSON results across driver/unlock modes."""
import json
import sys
from collections import defaultdict
from pathlib import Path


def load(root: Path):
    data = {}
    for mode_dir in sorted(root.glob("outputs-*")):
        mode = mode_dir.name.removeprefix("outputs-")
        for f in sorted(mode_dir.glob("*.json")):
            if f.name.endswith("-start.json") or "check" in f.name:
                continue
            try:
                records = json.loads(f.read_text())
            except Exception as exc:
                print(f"WARN {f}: {exc}", file=sys.stderr)
                continue
            if not isinstance(records, list):
                continue
            for rec in records:
                if not isinstance(rec, dict) or "token_sha256" not in rec:
                    continue
                data[(mode, f.stem, rec["profile"])] = rec
    return data


def main():
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "/home/tianyixia/models/bench-results")
    data = load(root)
    by_layout_profile = defaultdict(dict)
    for (mode, layout, profile), rec in data.items():
        by_layout_profile[(layout, profile)][mode] = rec
    summary = {}
    ok_all = True
    for (layout, profile), modes in sorted(by_layout_profile.items()):
        canonical_mode = sorted(modes)[0]
        canon = modes[canonical_mode]
        entries = {}
        for mode in sorted(modes):
            rec = modes[mode]
            indent = rec["token_sha256"] == canon["token_sha256"]
            first_diff = None
            if not indent:
                a = canon["token_ids"]
                b = rec["token_ids"]
                for i in range(max(len(a), len(b))):
                    if i >= len(a) or i >= len(b) or a[i] != b[i]:
                        first_diff = i
                        break
                ok_all = False
            entries[mode] = {
                "token_sha256": rec["token_sha256"],
                "matches_canonical": indent,
                "first_diff_index": first_diff,
                "contains_secret": rec.get("contains_secret"),
                "completion_tokens": rec.get("completion_tokens"),
                "text_prefix": rec.get("text_prefix", "")[:160],
            }
        summary[f"{layout}|{profile}"] = entries
        all_match = all(v["matches_canonical"] for v in entries.values())
        secrets = all(v.get("contains_secret") for v in entries.values())
        print(
            f"{layout:22s} {profile:8s} modes={len(entries)} "
            f"identical={'YES' if all_match else 'NO '} secret={'YES' if secrets else 'NO'}"
        )
        for mode, v in entries.items():
            if not v["matches_canonical"] or not v.get("contains_secret"):
                print(
                    f"  {mode}: sha={v['token_sha256'][:16]} "
                    f"first_diff={v['first_diff_index']} secret={v['contains_secret']} "
                    f"prefix={v['text_prefix']!r}"
                )
    out = root / "output-consistency.json"
    out.write_text(json.dumps(summary, indent=2) + "\n")
    print(f"results: {out}; all_identical={ok_all}")
    return 0 if ok_all else 1


if __name__ == "__main__":
    raise SystemExit(main())
