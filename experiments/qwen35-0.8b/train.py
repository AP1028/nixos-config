#!/usr/bin/env python3
"""DDP trainer for Qwen3.5-0.8B SFT and top-k logit KD on 2x2080Ti (FP16).

Run with:
  torchrun --standalone --nproc_per_node=2 train.py --stage sft ...
  torchrun --standalone --nproc_per_node=2 train.py --stage kd ...

Data format is produced by prepare_data.py / merge_teacher.py. Only assistant
positions get logits: a boolean logits_to_keep mask limits the LM head to the
target positions, which keeps the 248320-vocab logits manageable.
"""
from __future__ import annotations

import argparse
import contextlib
import json
import math
import os
import random
import time
from pathlib import Path

import torch
import torch.distributed as dist
import torch.nn.functional as F
from torch.nn.parallel import DistributedDataParallel as DDP
from torch.utils.data import DataLoader, Dataset, DistributedSampler
from transformers import AutoModelForImageTextToText, AutoTokenizer


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--stage", choices=["sft", "kd"], required=True)
    ap.add_argument("--model", default="/home/tianyixia/models/Qwen3.5-0.8B")
    ap.add_argument("--data", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--epochs", type=float, default=1.0)
    ap.add_argument("--lr", type=float, default=1e-5)
    ap.add_argument("--weight-decay", type=float, default=0.01)
    ap.add_argument("--warmup-ratio", type=float, default=0.03)
    ap.add_argument("--batch-size", type=int, default=1)
    ap.add_argument("--grad-accum", type=int, default=8)
    ap.add_argument("--ce-weight", type=float, default=0.5)
    ap.add_argument("--kd-weight", type=float, default=0.5)
    ap.add_argument("--max-steps", type=int, default=0)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--log-every", type=int, default=10)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--no-grad-checkpoint", action="store_true")
    ap.add_argument("--precision", choices=["fp32", "fp16", "bf16"], default="bf16")
    ap.add_argument("--grad-scale", type=float, default=65536.0)
    ap.add_argument("--disable-kernels", action="store_true")
    ap.add_argument("--save-final", action="store_true")
    args = ap.parse_args()

    rank = int(os.environ.get("RANK", "0"))
    local_rank = int(os.environ.get("LOCAL_RANK", "0"))
    world = int(os.environ.get("WORLD_SIZE", "1"))
    distributed = world > 1
    if distributed:
        dist.init_process_group("nccl")
    torch.cuda.set_device(local_rank)
    device = torch.device("cuda", local_rank)
    torch.manual_seed(args.seed + rank)
    random.seed(args.seed + rank)

    tokenizer = AutoTokenizer.from_pretrained(args.model)
    pad_id = tokenizer.pad_token_id or tokenizer.eos_token_id
    if tokenizer.pad_token_id is None:
        tokenizer.pad_token = tokenizer.eos_token

    print(f"rank={rank} loading data {args.data}", flush=True)
    data = torch.load(args.data, weights_only=False)
    if args.limit:
        data = data[: args.limit]
    if args.stage == "kd" and "teacher_ids" not in data[0]:
        raise RuntimeError("KD data has no teacher_ids")

    print(f"rank={rank} loading model {args.model}", flush=True)
    # Keep master parameters in FP32 and use FP16 autocast; GradScaler cannot
    # unscale FP16 gradients, and master weights also improve optimizer updates.
    model_kwargs = {}
    if args.disable_kernels:
        model_kwargs["use_kernels"] = False
    model = AutoModelForImageTextToText.from_pretrained(
        args.model, dtype=torch.float32, **model_kwargs
    )
    model.config.use_cache = False
    if not args.no_grad_checkpoint:
        model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})
    # The vision tower is not used for text-only training; freeze it.
    for name, p in model.named_parameters():
        if "visual" in name or "vision" in name:
            p.requires_grad = False
    model.to(device)
    model.train()
    if distributed:
        model = DDP(model, device_ids=[local_rank], find_unused_parameters=False)

    class DS(Dataset):
        def __len__(self):
            return len(data)

        def __getitem__(self, i):
            return data[i]

    def collate(batch):
        B = len(batch)
        maxT = max(len(x["input_ids"]) for x in batch)
        input_ids = torch.full((B, maxT), pad_id, dtype=torch.long)
        attn = torch.zeros((B, maxT), dtype=torch.long)
        keep = torch.zeros((B, maxT), dtype=torch.bool)
        labels = []
        kd = args.stage == "kd"
        if kd:
            maxA = max(x["assistant_len"] for x in batch)
            K = batch[0]["teacher_ids"].shape[1]
            tids = torch.zeros((B, maxA, K), dtype=torch.long)
            tlp = torch.full((B, maxA, K), -100.0, dtype=torch.float32)
            tail = torch.zeros((B, maxA), dtype=torch.float32)
            amask = torch.zeros((B, maxA), dtype=torch.bool)
        for i, x in enumerate(batch):
            ids = x["input_ids"]
            L = len(ids)
            P = int(x["prompt_len"])
            A = L - P
            input_ids[i, :L] = torch.tensor(ids, dtype=torch.long)
            attn[i, :L] = 1
            # target token t (P..L-1) is predicted by logit t-1
            keep[i, P - 1 : L - 1] = True
            labels.append(torch.tensor(ids[P:], dtype=torch.long))
            if kd:
                tids[i, :A] = x["teacher_ids"].long()
                tlp[i, :A] = x["teacher_lp"].float()
                tail[i, :A] = x["tail"].float()
                amask[i, :A] = True
        targets = torch.cat(labels)
        out = {
            "input_ids": input_ids,
            "attention_mask": attn,
            "keep_mask": keep,
            "targets": targets,
        }
        if kd:
            out["teacher_ids"] = tids[amask]
            out["teacher_lp"] = tlp[amask]
            out["teacher_tail"] = tail[amask]
        return out

    sampler = DistributedSampler(DS(), num_replicas=world, rank=rank, shuffle=True, seed=args.seed)
    loader = DataLoader(
        DS(),
        batch_size=args.batch_size,
        sampler=sampler,
        collate_fn=collate,
        num_workers=0,
        drop_last=False,
    )

    optimizer = torch.optim.AdamW(
        [p for p in model.parameters() if p.requires_grad],
        lr=args.lr,
        weight_decay=args.weight_decay,
        betas=(0.9, 0.95),
    )
    use_amp = args.precision != "fp32"
    amp_dtype = torch.float16 if args.precision == "fp16" else torch.bfloat16
    use_scaler = args.precision == "fp16"
    scaler = None
    if use_scaler:
        try:
            scaler = torch.amp.GradScaler("cuda", init_scale=args.grad_scale)
        except Exception:
            scaler = torch.cuda.amp.GradScaler(init_scale=args.grad_scale)

    steps_per_epoch = math.ceil(len(loader) / args.grad_accum)
    if args.epochs < 1:
        total_steps = max(1, int(steps_per_epoch * args.epochs))
    else:
        total_steps = max(1, int(steps_per_epoch * args.epochs))
    if args.max_steps:
        total_steps = min(total_steps, args.max_steps)
    warmup = max(1, int(total_steps * args.warmup_ratio))

    def lr_lambda(step):
        if step < warmup:
            return float(step + 1) / warmup
        progress = (step - warmup) / max(1, total_steps - warmup)
        return 0.5 * (1.0 + math.cos(math.pi * min(1.0, progress)))

    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda)
    print(
        f"rank={rank} examples={len(data)} local_batches={len(loader)} effective_batch={world*args.batch_size*args.grad_accum} total_steps={total_steps}",
        flush=True,
    )

    epoch_mode = args.epochs >= 1
    total_epochs = int(math.ceil(args.epochs)) if not epoch_mode else int(args.epochs)
    # For fractional epochs (e.g. 0.1) use max_steps.
    step = 0
    micro = 0
    t_start = time.time()
    tokens_seen = 0
    loss_sum = 0.0
    ce_sum = 0.0
    kd_sum = 0.0
    nlog = 0
    stop = False

    for epoch in range(max(1, total_epochs)):
        sampler.set_epoch(epoch)
        optimizer.zero_grad(set_to_none=True)
        for batch in loader:
            for k in batch:
                if torch.is_tensor(batch[k]):
                    batch[k] = batch[k].to(device)
            amp_ctx = (
                torch.amp.autocast("cuda", dtype=amp_dtype)
                if use_amp
                else contextlib.nullcontext()
            )
            with amp_ctx:
                out = model(
                    input_ids=batch["input_ids"],
                    attention_mask=batch["attention_mask"],
                    logits_to_keep=batch["keep_mask"],
                    use_cache=False,
                )
                logits = out.logits
                targets = batch["targets"]
                N = targets.shape[0]
                chunk = 128
                ce_total = torch.zeros((), device=device)
                kd_total = torch.zeros((), device=device)
                for s in range(0, N, chunk):
                    l = logits[s : s + chunk].float()
                    t = targets[s : s + chunk]
                    logz = torch.logsumexp(l, dim=-1)
                    ce_total = ce_total + (
                        logz - l.gather(1, t[:, None]).squeeze(1)
                    ).sum()
                    if args.stage == "kd":
                        tids = batch["teacher_ids"][s : s + chunk]
                        tlp = batch["teacher_lp"][s : s + chunk]
                        q_tail = batch["teacher_tail"][s : s + chunk]
                        s_top = l.gather(1, tids)
                        s_logp = s_top - logz[:, None]
                        p_top = torch.exp(s_logp)
                        p_tail = (1.0 - p_top.sum(-1)).clamp_min(1e-7)
                        log_p_tail = torch.log(p_tail)
                        q = torch.exp(tlp)
                        q = torch.where(tlp > -50.0, q, torch.zeros_like(q))
                        kl = torch.where(
                            q > 1e-12, q * (tlp - s_logp), torch.zeros_like(q)
                        ).sum(-1)
                        q_tail = q_tail.clamp_min(0.0)
                        kl = kl + torch.where(
                            q_tail > 1e-8,
                            q_tail * (torch.log(q_tail.clamp_min(1e-12)) - log_p_tail),
                            torch.zeros_like(q_tail),
                        )
                        kd_total = kd_total + kl.sum()
                ce = ce_total / N
                kd_val = kd_total / N if args.stage == "kd" else torch.zeros((), device=device)
                loss = args.ce_weight * ce + args.kd_weight * kd_val
            if use_scaler:
                scaler.scale(loss).backward()
            else:
                loss.backward()
            micro += 1
            tokens_seen += int(batch["targets"].numel())
            loss_sum += float(loss.detach())
            ce_sum += float(ce.detach())
            kd_sum += float(kd_val.detach())
            nlog += 1
            if micro % args.grad_accum == 0:
                if use_scaler:
                    scaler.unscale_(optimizer)
                grad_norm = torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
                if use_scaler:
                    scaler.step(optimizer)
                    scaler.update()
                else:
                    optimizer.step()
                optimizer.zero_grad(set_to_none=True)
                scheduler.step()
                step += 1
                if step % args.log_every == 0 and rank == 0:
                    elapsed = time.time() - t_start
                    print(
                        json.dumps(
                            {
                                "step": step,
                                "micro": micro,
                                "lr": optimizer.param_groups[0]["lr"],
                                "loss": loss_sum / max(1, nlog),
                                "ce": ce_sum / max(1, nlog),
                                "kd": kd_sum / max(1, nlog),
                                "grad_norm": float(grad_norm),
                                "tokens": tokens_seen,
                                "tok_per_s": tokens_seen / max(1e-6, elapsed),
                                "elapsed_s": elapsed,
                            }
                        ),
                        flush=True,
                    )
                    loss_sum = ce_sum = kd_sum = 0.0
                    nlog = 0
                if args.max_steps and step >= args.max_steps:
                    stop = True
                    break
        if stop:
            break

    if rank == 0:
        out = Path(args.out)
        out.mkdir(parents=True, exist_ok=True)
        raw = model.module if hasattr(model, "module") else model
        raw.save_pretrained(out)
        tokenizer.save_pretrained(out)
        (out / "train_args.json").write_text(
            json.dumps({**vars(args), "steps": step, "tokens_seen": tokens_seen}, indent=2)
        )
        print(f"saved {out}", flush=True)
    if distributed:
        dist.barrier()
        dist.destroy_process_group()


if __name__ == "__main__":
    main()
