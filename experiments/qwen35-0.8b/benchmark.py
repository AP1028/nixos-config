#!/usr/bin/env python3
"""Small capability benchmark for Qwen3.5-0.8B.

Suites:
  * gsm8k      : 200 fixed test problems, final numeric answer exact match
  * humaneval  : full 164 problems, pass@1 by executing generated Python
  * spider     : 100 Agentic SQLite tasks; model may call run_sql then submit SQL

The agentic suite deliberately uses a very small tool protocol that is easy to
parse for a 0.8B model. All suites are deterministic (greedy decoding).
"""
from __future__ import annotations

import argparse
import json
import os
import random
import re
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

import torch
from transformers import AutoModelForImageTextToText, AutoTokenizer

DATA = Path("/training/data")
BENCH = DATA / "bench"
SPIDER = BENCH / "spider" / "spider_data"


def read_jsonl(path: Path):
    rows = []
    with path.open() as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def write_jsonl(path: Path, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")


def strip_eos(text: str) -> str:
    for marker in ("<|im_end|>", "<|endoftext|>"):
        if marker in text:
            text = text.split(marker)[0]
    return text.strip()


def clean_number(s: str):
    s = s.strip().replace(",", "").replace("$", "").replace("%", "")
    s = s.replace("−", "-")
    try:
        x = float(s)
        if abs(x - round(x)) < 1e-6:
            return str(int(round(x)))
        return repr(round(x, 6))
    except Exception:
        return s


def gsm_answer(text: str):
    if "####" in text:
        tail = text.rsplit("####", 1)[1]
        m = re.search(r"[-+]?\d[\d,]*(?:\.\d+)?", tail)
        if m:
            return clean_number(m.group(0))
    nums = re.findall(r"[-+]?\d[\d,]*(?:\.\d+)?", text)
    return clean_number(nums[-1]) if nums else None


def extract_code(text: str):
    text = strip_eos(text)
    blocks = re.findall(r"```(?:python)?\s*(.*?)```", text, re.S)
    if blocks:
        return blocks[0].strip()
    # If the answer starts with a def, take from there.
    idx = text.find("def ")
    if idx >= 0:
        return text[idx:].strip()
    return text.strip()


def exec_humaneval(code: str, tests: str, entry_point: str, timeout: int = 5) -> bool:
    script = (
        "import sys\n"
        "ns = {}\n"
        "code = " + repr(code) + "\n"
        "exec(code, ns)\n"
        "tests = " + repr(tests) + "\n"
        "exec(tests, ns)\n"
        "ns['check'](ns[" + repr(entry_point) + "])\n"
        "print('OK')\n"
    )
    try:
        r = subprocess.run(
            [sys.executable, "-c", script],
            capture_output=True,
            timeout=timeout,
            text=True,
        )
        return r.returncode == 0 and "OK" in r.stdout
    except subprocess.TimeoutExpired:
        return False
    except Exception:
        return False


def canon_rows(rows):
    out = []
    for row in rows:
        vals = []
        for v in row:
            if isinstance(v, float):
                vals.append(round(v, 4))
            elif isinstance(v, bytes):
                vals.append(v.decode("utf-8", "replace"))
            else:
                vals.append(v)
        out.append(tuple(vals))
    # order-insensitive multiset comparison
    return sorted(out, key=lambda r: repr(r))


def run_sql(db_path: Path, sql: str):
    if not sql or not sql.strip():
        return None, "empty SQL"
    conn = None
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=10)
        conn.execute("PRAGMA query_only = ON")
        cur = conn.execute(sql)
        rows = cur.fetchall()
        cols = [d[0] for d in cur.description] if cur.description else []
        return (cols, rows), None
    except Exception as e:
        return None, f"{type(e).__name__}: {e}"
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def format_result(res, max_rows=20):
    if res is None:
        return "No result."
    cols, rows = res
    lines = [" | ".join(str(c) for c in cols)]
    for row in rows[:max_rows]:
        lines.append(" | ".join("NULL" if v is None else str(v) for v in row))
    if len(rows) > max_rows:
        lines.append(f"... ({len(rows)} rows total)")
    if not rows:
        lines.append("(0 rows)")
    return "\n".join(lines)


def schema_for(db_id: str, tables_by_db):
    info = tables_by_db[db_id]
    tnames = info["table_names_original"]
    cnames = info["column_names_original"]
    ctypes = info["column_types"]
    pks = set(info.get("primary_keys", []))
    fks = info.get("foreign_keys", [])
    cols_by_t = {i: [] for i in range(len(tnames))}
    for ci, (ti, cn) in enumerate(cnames):
        if ti < 0:
            continue
        pk = " PK" if ci in pks else ""
        cols_by_t[ti].append(f"{cn} {ctypes[ci]}{pk}")
    fk_lines = []
    for a, b in fks:
        ta, ca = cnames[a]
        tb, cb = cnames[b]
        if ta >= 0 and tb >= 0:
            fk_lines.append(f"{tnames[ta]}.{ca} -> {tnames[tb]}.{cb}")
    lines = []
    for ti, tn in enumerate(tnames):
        lines.append(f"Table {tn}: " + ", ".join(cols_by_t.get(ti, [])))
    if fk_lines:
        lines.append("Foreign keys: " + "; ".join(fk_lines))
    return "\n".join(lines)


SYSTEM_AGENT = """You are a SQLite SQL agent. You may use two tools:
- run_sql: execute a SQL statement and see its result.
- submit: submit your final SQL statement for grading.

Reply with exactly one JSON object and nothing else:
{"tool": "run_sql", "sql": "SELECT ..."}
or
{"tool": "submit", "sql": "SELECT ..."}

Use run_sql to inspect the database when useful, then submit the final SQL.
Do not write prose. Only use valid SQLite syntax."""


def parse_tool(text: str):
    text = strip_eos(text)
    # Prefer fenced / bare JSON objects.
    candidates = re.findall(r"\{.*?\}", text, re.S)
    for c in reversed(candidates):
        try:
            obj = json.loads(c)
        except Exception:
            continue
        if isinstance(obj, dict):
            tool = obj.get("tool") or obj.get("name")
            sql = obj.get("sql")
            if sql is None and isinstance(obj.get("args"), dict):
                sql = obj["args"].get("sql")
            if tool in ("run_sql", "submit") and isinstance(sql, str):
                return tool, sql
    # Fallback: plain SQL statement.
    m = re.search(r"(SELECT\s+.*?)(?:;|$)", text, re.S | re.I)
    if m:
        return "submit", m.group(1).strip()
    return None, None


def generate_batch(model, tokenizer, prompts, max_new_tokens, thinking=False, batch_size=4):
    tokenizer.padding_side = "left"
    outs = []
    for i in range(0, len(prompts), batch_size):
        chunk = prompts[i : i + batch_size]
        texts = [
            tokenizer.apply_chat_template(
                [{"role": "user", "content": p}],
                tokenize=False,
                add_generation_prompt=True,
                enable_thinking=thinking,
            )
            for p in chunk
        ]
        enc = tokenizer(texts, return_tensors="pt", padding=True, add_special_tokens=False)
        enc = {k: v.to(model.device) for k, v in enc.items()}
        with torch.inference_mode():
            out = model.generate(
                **enc,
                max_new_tokens=max_new_tokens,
                do_sample=False,
                use_cache=True,
                pad_token_id=tokenizer.pad_token_id,
                eos_token_id=tokenizer.eos_token_id,
            )
        new = out[:, enc["input_ids"].shape[1] :]
        for row in new:
            outs.append(tokenizer.decode(row, skip_special_tokens=False))
        print(f"  generated {min(i + batch_size, len(prompts))}/{len(prompts)}", flush=True)
    return outs


def generate_one(model, tokenizer, system, user, max_new_tokens, thinking=False):
    texts = []
    for content in (system, user):
        pass
    messages = []
    if system:
        messages.append({"role": "system", "content": system})
    messages.append({"role": "user", "content": user})
    text = tokenizer.apply_chat_template(
        messages, tokenize=False, add_generation_prompt=True, enable_thinking=thinking
    )
    enc = tokenizer(text, return_tensors="pt", add_special_tokens=False).to(model.device)
    with torch.inference_mode():
        out = model.generate(
            **enc,
            max_new_tokens=max_new_tokens,
            do_sample=False,
            use_cache=True,
            pad_token_id=tokenizer.pad_token_id,
            eos_token_id=tokenizer.eos_token_id,
        )
    return strip_eos(tokenizer.decode(out[0, enc["input_ids"].shape[1] :], skip_special_tokens=False))


def run_gsm8k(model, tokenizer, limit, thinking, max_new_tokens):
    rows = read_jsonl(BENCH / "gsm8k_test.jsonl")
    rng = random.Random(42)
    rng.shuffle(rows)
    rows = rows[:limit]
    prompts = [
        "Solve the following math problem. Show your work, then put the final answer on the last line in the form '#### <number>'.\n\n"
        + r["question"]
        for r in rows
    ]
    texts = generate_batch(model, tokenizer, prompts, max_new_tokens, thinking=thinking)
    records = []
    for r, t in zip(rows, texts):
        pred = gsm_answer(t)
        gold = gsm_answer(r["answer"])
        records.append(
            {
                "id": None,
                "question": r["question"],
                "gold": gold,
                "pred": pred,
                "correct": pred is not None and gold is not None and pred == gold,
                "output": t,
            }
        )
    acc = sum(x["correct"] for x in records) / len(records)
    return {"accuracy": acc, "n": len(records), "records": records}


def run_humaneval(model, tokenizer, limit, thinking, max_new_tokens):
    rows = read_jsonl(BENCH / "HumanEval.jsonl")
    rows = rows[:limit]
    prompts = [
        "Write a complete Python solution for the following problem. Return only the code in a ```python block.\n\n"
        + r["prompt"]
        for r in rows
    ]
    texts = generate_batch(model, tokenizer, prompts, max_new_tokens, thinking=thinking)
    records = []
    for r, t in zip(rows, texts):
        code = extract_code(t)
        ok = exec_humaneval(code, r["test"], r["entry_point"])
        records.append(
            {
                "task_id": r["task_id"],
                "correct": ok,
                "output": t,
                "code": code,
            }
        )
    acc = sum(x["correct"] for x in records) / len(records)
    return {"pass@1": acc, "n": len(records), "records": records}


def load_spider_tasks(limit):
    dev = json.load(open(SPIDER / "dev.json"))
    tables = json.load(open(SPIDER / "tables.json"))
    by_db = {x["db_id"]: x for x in tables}
    rng = random.Random(42)
    rng.shuffle(dev)
    tasks = []
    for item in dev:
        db_id = item["db_id"]
        if db_id not in by_db:
            continue
        db_path = SPIDER / "database" / db_id / f"{db_id}.sqlite"
        if not db_path.exists():
            continue
        res, err = sqlite3_run_gold(db_path, item["query"])
        if err:
            continue
        if res is None or len(res[1]) == 0:
            continue
        schema = schema_for(db_id, by_db)
        if len(schema) > 7000:
            continue
        tasks.append(
            {
                "db_id": db_id,
                "db_path": str(db_path),
                "question": item["question"],
                "gold_sql": item["query"],
                "schema": schema,
                "gold_result": canon_rows(res[1]),
            }
        )
        if len(tasks) >= limit:
            break
    return tasks


def sqlite3_run_gold(db_path, sql):
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=10)
        cur = conn.execute(sql)
        rows = cur.fetchall()
        cols = [d[0] for d in cur.description] if cur.description else []
        conn.close()
        return (cols, rows), None
    except Exception as e:
        return None, str(e)


def run_spider(model, tokenizer, limit, thinking, max_new_tokens):
    tasks = load_spider_tasks(limit)
    records = []
    for i, task in enumerate(tasks):
        schema = task["schema"]
        question = task["question"]
        user = (
            f"Database id: {task['db_id']}\n"
            f"Schema:\n{schema}\n\n"
            f"Question: {question}\n"
            "Find the SQL that answers the question. You may call run_sql to inspect data. "
            "Call submit with your final SQL."
        )
        # Build a small multi-turn conversation; tool observations are put in user turns.
        messages = [
            {"role": "system", "content": SYSTEM_AGENT},
            {"role": "user", "content": user},
        ]
        trace = []
        final_sql = None
        tool_calls = 0
        parse_errors = 0
        for step in range(4):
            text = tokenizer.apply_chat_template(
                messages, tokenize=False, add_generation_prompt=True, enable_thinking=False
            )
            enc = tokenizer(text, return_tensors="pt", add_special_tokens=False).to(model.device)
            with torch.inference_mode():
                out = model.generate(
                    **enc,
                    max_new_tokens=256,
                    do_sample=False,
                    use_cache=True,
                    pad_token_id=tokenizer.pad_token_id,
                    eos_token_id=tokenizer.eos_token_id,
                )
            raw = strip_eos(tokenizer.decode(out[0, enc["input_ids"].shape[1] :], skip_special_tokens=False))
            trace.append({"role": "assistant", "text": raw})
            tool, sql = parse_tool(raw)
            messages.append({"role": "assistant", "content": raw})
            if tool is None:
                parse_errors += 1
                messages.append(
                    {"role": "user", "content": "Invalid format. Reply with one JSON object using run_sql or submit."}
                )
                continue
            tool_calls += 1
            if tool == "run_sql":
                res, err = run_sql(Path(task["db_path"]), sql)
                obs = format_result(res) if err is None else f"Error: {err}"
                trace.append({"role": "tool", "sql": sql, "result": obs})
                messages.append({"role": "user", "content": "Tool result for run_sql:\n" + obs})
                continue
            final_sql = sql
            break
        correct = False
        error = None
        if final_sql is not None:
            res, err = run_sql(Path(task["db_path"]), final_sql)
            if err is None:
                correct = canon_rows(res[1]) == task["gold_result"]
            else:
                error = err
        records.append(
            {
                "db_id": task["db_id"],
                "question": question,
                "gold_sql": task["gold_sql"],
                "final_sql": final_sql,
                "correct": correct,
                "error": error,
                "tool_calls": tool_calls,
                "parse_errors": parse_errors,
                "steps": len(trace),
                "trace": trace,
            }
        )
        print(f"  spider {i+1}/{len(tasks)} correct={correct}", flush=True)
    acc = sum(x["correct"] for x in records) / len(records)
    return {
        "execution_accuracy": acc,
        "n": len(records),
        "mean_tool_calls": sum(x["tool_calls"] for x in records) / len(records),
        "parse_errors": sum(x["parse_errors"] for x in records),
        "records": records,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="/home/tianyixia/models/Qwen3.5-0.8B")
    ap.add_argument("--out", required=True)
    ap.add_argument("--suites", default="gsm8k,humaneval,spider")
    ap.add_argument("--limit-gsm8k", type=int, default=200)
    ap.add_argument("--limit-humaneval", type=int, default=164)
    ap.add_argument("--limit-spider", type=int, default=100)
    ap.add_argument("--thinking", action="store_true")
    ap.add_argument("--gsm8k-max-new", type=int, default=1024)
    ap.add_argument("--humaneval-max-new", type=int, default=512)
    ap.add_argument("--spider-max-new", type=int, default=256)
    ap.add_argument("--batch-size", type=int, default=4)
    args = ap.parse_args()

    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    print("loading model", args.model, flush=True)
    tokenizer = AutoTokenizer.from_pretrained(args.model)
    if tokenizer.pad_token_id is None:
        tokenizer.pad_token = tokenizer.eos_token
    model = AutoModelForImageTextToText.from_pretrained(
        args.model, dtype=torch.float16, device_map={"": 0}
    )
    model.eval()
    print("model loaded", flush=True)

    suites = [s.strip() for s in args.suites.split(",") if s.strip()]
    summary = {"model": args.model, "thinking": args.thinking, "suites": {}}
    t0 = time.time()
    if "gsm8k" in suites:
        print("running GSM8K", flush=True)
        res = run_gsm8k(model, tokenizer, args.limit_gsm8k, args.thinking, args.gsm8k_max_new)
        write_jsonl(out_dir / "gsm8k.jsonl", res["records"])
        summary["suites"]["gsm8k"] = {k: v for k, v in res.items() if k != "records"}
        print("GSM8K", summary["suites"]["gsm8k"], flush=True)
    if "humaneval" in suites:
        print("running HumanEval", flush=True)
        res = run_humaneval(
            model, tokenizer, args.limit_humaneval, args.thinking, args.humaneval_max_new
        )
        write_jsonl(out_dir / "humaneval.jsonl", res["records"])
        summary["suites"]["humaneval"] = {k: v for k, v in res.items() if k != "records"}
        print("HumanEval", summary["suites"]["humaneval"], flush=True)
    if "spider" in suites:
        print("running Spider agent", flush=True)
        res = run_spider(model, tokenizer, args.limit_spider, args.thinking, args.spider_max_new)
        write_jsonl(out_dir / "spider.jsonl", res["records"])
        summary["suites"]["spider"] = {k: v for k, v in res.items() if k != "records"}
        print("Spider", summary["suites"]["spider"], flush=True)
    summary["elapsed_s"] = time.time() - t0
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2))
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
