#!/usr/bin/env python3
"""NCCL all-reduce bandwidth for selected GPU sets (runs inside the vLLM image)."""
import argparse
import datetime
import json
import os
import socket
import tempfile
import time

import torch
import torch.distributed as dist
import torch.multiprocessing as mp


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def worker(rank, devices, sizes_mb, iters, init_file, port, out_dir):
    os.environ["MASTER_ADDR"] = "127.0.0.1"
    os.environ["MASTER_PORT"] = str(port)
    os.environ.setdefault("NCCL_DEBUG", "WARN")
    torch.cuda.set_device(devices[rank])
    torch.cuda.init()
    dist.init_process_group(
        "nccl",
        init_method=f"file://{init_file}",
        rank=rank,
        world_size=len(devices),
        timeout=datetime.timedelta(seconds=120),
    )
    results = {}
    world = len(devices)
    for mb in sizes_mb:
        numel = int(mb) * 1024 * 1024 // 4
        t = torch.ones(numel, dtype=torch.float32, device=f"cuda:{devices[rank]}")
        for _ in range(3):
            dist.all_reduce(t)
        torch.cuda.synchronize()
        dist.barrier()
        verify = torch.ones(numel, dtype=torch.float32, device=f"cuda:{devices[rank]}")
        dist.all_reduce(verify)
        ok = bool(torch.all(verify == world).item())
        del verify
        t = torch.ones(numel, dtype=torch.float32, device=f"cuda:{devices[rank]}")
        start = time.perf_counter()
        for _ in range(iters):
            dist.all_reduce(t)
        torch.cuda.synchronize()
        dist.barrier()
        elapsed = (time.perf_counter() - start) / iters
        if rank == 0:
            alg = (numel * 4) / elapsed / 1e9
            bus = alg * 2.0 * (world - 1) / world
            results[str(mb)] = {
                "size_mib": mb,
                "seconds": elapsed,
                "alg_bw_gbps": alg,
                "bus_bw_gbps": bus,
                "correct": ok,
            }
    if rank == 0:
        with open(os.path.join(out_dir, f"nccl-{devices[0]}_{'_'.join(str(d) for d in devices)}.json"), "w") as fh:
            json.dump(results, fh, indent=2)
    dist.destroy_process_group()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--configs", default="0,1;2,3;0,2;0,3;0,1,2,3")
    ap.add_argument("--sizes-mb", default="64,256")
    ap.add_argument("--iters", type=int, default=20)
    ap.add_argument("--out", required=True)
    ap.add_argument("--work-dir", default="/tmp/nccl-bench")
    args = ap.parse_args()
    os.makedirs(args.work_dir, exist_ok=True)
    sizes = [int(x) for x in args.sizes_mb.split(",") if x]
    all_results = []
    for cfg in [c.strip() for c in args.configs.split(";") if c.strip()]:
        devices = [int(x) for x in cfg.split(",") if x]
        port = free_port()
        with tempfile.NamedTemporaryFile(prefix="rendezvous-", dir=args.work_dir, delete=False) as fh:
            init_file = fh.name
        os.unlink(init_file)
        print(f"NCCL config {devices} ...", flush=True)
        mp.spawn(
            worker,
            args=(devices, sizes, args.iters, init_file, port, args.work_dir),
            nprocs=len(devices),
            join=True,
        )
        per = {}
        base = os.path.join(args.work_dir, f"nccl-{devices[0]}_{'_'.join(str(d) for d in devices)}.json")
        with open(base) as fh:
            per = json.load(fh)
        all_results.append({"devices": devices, "results": per})
        print(json.dumps({"devices": devices, **per}, indent=2), flush=True)
        try:
            os.unlink(init_file)
        except FileNotFoundError:
            pass
    with open(args.out, "w") as fh:
        json.dump(all_results, fh, indent=2)
    print(f"Saved: {args.out}", flush=True)


if __name__ == "__main__":
    main()
