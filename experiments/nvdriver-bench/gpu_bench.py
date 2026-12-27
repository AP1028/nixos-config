#!/usr/bin/env python3
"""GPU peer-copy matrix and tensor-core microbenchmark (runs inside the vLLM image)."""
import argparse
import ctypes
import ctypes.util
import json
import time
import torch


def load_cudart():
    candidates = [
        "libcudart.so",
        "libcudart.so.13",
        "libcudart.so.12",
        "/usr/local/cuda/lib64/libcudart.so",
        "/usr/local/cuda/lib64/libcudart.so.13",
        "/usr/local/cuda/lib64/libcudart.so.12",
    ]
    for name in candidates:
        try:
            lib = ctypes.CDLL(name)
            if hasattr(lib, "cudaMemcpyPeerAsync"):
                return lib
        except OSError:
            continue
    found = ctypes.util.find_library("cudart")
    if found:
        try:
            lib = ctypes.CDLL(found)
            if hasattr(lib, "cudaMemcpyPeerAsync"):
                return lib
        except OSError:
            pass
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--copy-mib", type=int, default=256)
    ap.add_argument("--copy-iters", type=int, default=5)
    ap.add_argument("--gemm-size", type=int, default=4096)
    ap.add_argument("--gemm-iters", type=int, default=10)
    args = ap.parse_args()

    result = {
        "torch_version": torch.__version__,
        "torch_cuda_version": torch.version.cuda,
        "device_count": torch.cuda.device_count(),
        "devices": [],
        "peer_access": {},
        "peer_copy_gbps": {},
        "torch_copy_gbps": {},
        "fp16_gemm_tflops": {},
        "fp32_gemm_tflops": {},
    }
    for i in range(torch.cuda.device_count()):
        props = torch.cuda.get_device_properties(i)
        result["devices"].append(
            {
                "index": i,
                "name": props.name,
                "major": props.major,
                "minor": props.minor,
                "total_memory_mib": props.total_memory // (1024 * 1024),
            }
        )

    # Initialize a context on every device.
    torch.cuda.init()
    for i in range(torch.cuda.device_count()):
        torch.cuda.set_device(i)
        torch.empty(1, device=f"cuda:{i}")

    cudart = load_cudart()
    result["cudart"] = "loaded" if cudart is not None else "missing"
    can = ctypes.c_int(0)
    peer = {}
    if cudart is not None:
        for i in range(torch.cuda.device_count()):
            for j in range(torch.cuda.device_count()):
                if i == j:
                    peer[f"{i}->{j}"] = True
                    continue
                rc = cudart.cudaDeviceCanAccessPeer(ctypes.byref(can), i, j)
                peer[f"{i}->{j}"] = bool(rc == 0 and can.value)
        result["peer_access"] = peer

    # Direct peer copy matrix using cudaMemcpyPeerAsync; fall back to torch copy.
    n = args.copy_mib * 1024 * 1024
    tensors = []
    for i in range(torch.cuda.device_count()):
        t = torch.empty(n, dtype=torch.uint8, device=f"cuda:{i}")
        t.fill_((i + 11) % 251 + 1)
        tensors.append(t)
    torch.cuda.synchronize()

    def copy_peer(dst_dev, src_dev):
        if cudart is not None:
            cudart.cudaSetDevice(dst_dev)
            rc = cudart.cudaMemcpyPeerAsync(
                ctypes.c_void_p(tensors[dst_dev].data_ptr()),
                ctypes.c_int(dst_dev),
                ctypes.c_void_p(tensors[src_dev].data_ptr()),
                ctypes.c_int(src_dev),
                ctypes.c_size_t(n),
                ctypes.c_void_p(0),
            )
            if rc != 0:
                raise RuntimeError(f"cudaMemcpyPeerAsync failed rc={rc}")
        else:
            tensors[dst_dev].copy_(tensors[src_dev])

    for i in range(torch.cuda.device_count()):
        for j in range(torch.cuda.device_count()):
            if i == j:
                continue
            key = f"{i}->{j}"
            try:
                copy_peer(j, i)
                torch.cuda.synchronize()
                # Warmup
                torch.cuda.set_device(j)
                for _ in range(2):
                    copy_peer(j, i)
                torch.cuda.synchronize()
                t0 = time.perf_counter()
                for _ in range(args.copy_iters):
                    copy_peer(j, i)
                torch.cuda.synchronize()
                elapsed = time.perf_counter() - t0
                # Verify one byte using a tiny host copy.
                ok = int(tensors[i][0].item()) == int(tensors[j][0].item())
                result["peer_copy_gbps"][key] = {
                    "bandwidth_gbps": n * args.copy_iters / elapsed / 1e9,
                    "seconds": elapsed,
                    "verified": bool(ok),
                }
            except Exception as exc:  # noqa: BLE001
                result["peer_copy_gbps"][key] = {"error": f"{type(exc).__name__}: {exc}"}
    del tensors
    torch.cuda.empty_cache()

    # Torch copy_ (SM copy kernel / peer path) matrix. This distinguishes
    # NVLink pairs from PCIe-switch pairs even when the copy engine path is
    # bottlenecked by the PCIe switch.
    tensors = []
    for i in range(torch.cuda.device_count()):
        t = torch.empty(n, dtype=torch.uint8, device=f"cuda:{i}")
        t.fill_((i + 17) % 251 + 1)
        tensors.append(t)
    torch.cuda.synchronize()
    for i in range(torch.cuda.device_count()):
        for j in range(torch.cuda.device_count()):
            if i == j:
                continue
            key = f"{i}->{j}"
            try:
                torch.cuda.set_device(j)
                tensors[j].copy_(tensors[i])
                torch.cuda.synchronize()
                torch.cuda.set_device(j)
                for _ in range(2):
                    tensors[j].copy_(tensors[i])
                torch.cuda.synchronize()
                t0 = time.perf_counter()
                for _ in range(args.copy_iters):
                    tensors[j].copy_(tensors[i])
                torch.cuda.synchronize()
                elapsed = time.perf_counter() - t0
                ok = int(tensors[i][0].item()) == int(tensors[j][0].item())
                result["torch_copy_gbps"][key] = {
                    "bandwidth_gbps": n * args.copy_iters / elapsed / 1e9,
                    "seconds": elapsed,
                    "verified": bool(ok),
                }
            except Exception as exc:  # noqa: BLE001
                result["torch_copy_gbps"][key] = {"error": f"{type(exc).__name__}: {exc}"}
    del tensors
    torch.cuda.empty_cache()

    # Tensor-core and FP32 GEMM microbenchmarks on every GPU.
    for i in range(torch.cuda.device_count()):
        torch.cuda.set_device(i)
        a16 = torch.randn(args.gemm_size, args.gemm_size, device=f"cuda:{i}", dtype=torch.float16)
        b16 = torch.randn(args.gemm_size, args.gemm_size, device=f"cuda:{i}", dtype=torch.float16)
        try:
            torch.mm(a16, b16)
            torch.cuda.synchronize()
            for _ in range(3):
                torch.mm(a16, b16)
            torch.cuda.synchronize()
            t0 = time.perf_counter()
            for _ in range(args.gemm_iters):
                torch.mm(a16, b16)
            torch.cuda.synchronize()
            elapsed = time.perf_counter() - t0
            result["fp16_gemm_tflops"][str(i)] = (
                2.0 * args.gemm_size**3 * args.gemm_iters / elapsed / 1e12
            )
        except Exception as exc:  # noqa: BLE001
            result["fp16_gemm_tflops"][str(i)] = {"error": f"{type(exc).__name__}: {exc}"}
        finally:
            del a16, b16
            torch.cuda.empty_cache()

        a32 = torch.randn(2048, 2048, device=f"cuda:{i}", dtype=torch.float32)
        b32 = torch.randn(2048, 2048, device=f"cuda:{i}", dtype=torch.float32)
        try:
            torch.mm(a32, b32)
            torch.cuda.synchronize()
            for _ in range(2):
                torch.mm(a32, b32)
            torch.cuda.synchronize()
            t0 = time.perf_counter()
            for _ in range(5):
                torch.mm(a32, b32)
            torch.cuda.synchronize()
            elapsed = time.perf_counter() - t0
            result["fp32_gemm_tflops"][str(i)] = 2.0 * 2048**3 * 5 / elapsed / 1e12
        except Exception as exc:  # noqa: BLE001
            result["fp32_gemm_tflops"][str(i)] = {"error": f"{type(exc).__name__}: {exc}"}
        finally:
            del a32, b32
            torch.cuda.empty_cache()

    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(result, fh, indent=2)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
