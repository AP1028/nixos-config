# 8-driver matrix report

## vLLM deterministic output + single-request timings

Prompt: identical deterministic prompt per I/O profile; `temperature=0`, `seed=0`, greedy; 4K/128 and 32K/512. Prefill/decode tok/s are from the streaming response.

### 4K/128

| Driver config | Layout | Prefill tok/s | Decode tok/s | Tokens | Out SHA | Prefix OK |
|---|---|---:|---:|---:|---|---|
| stock | TP2 + dspark | 4820.1 | 426.0 | 128 | 3da62d4860f7 | True |
| stock | TP4 + dspark | 1916.6 | 294.7 | 128 | 3da62d4860f7 | True |
| stock | TP2xPP2 + dspark | 3895.9 | 395.4 | 128 | 3da62d4860f7 | True |
| stock | PP4 + dspark | 3283.3 | 276.3 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | TP2 + dspark | 5235.9 | 427.7 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | TP4 + dspark | 1975.0 | 292.8 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | TP2xPP2 + dspark | 4190.7 | 398.1 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | PP4 + dspark | 3542.7 | 278.4 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | TP2 + dspark | 1939.1 | 301.0 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | TP4 + dspark | 639.8 | 223.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | TP2xPP2 + dspark | 2221.9 | 285.7 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | PP4 + dspark | 3177.8 | 276.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | TP2 + dspark | 2035.6 | 303.8 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | TP4 + dspark | 1069.9 | 227.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | TP2xPP2 + dspark | 2291.9 | 305.4 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | PP4 + dspark | 3415.7 | 294.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | TP2 + dspark | 4298.5 | 422.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | TP4 + dspark | 5383.9 | 463.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | TP2xPP2 + dspark | 3788.4 | 390.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | PP4 + dspark | 3415.6 | 294.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | TP2 + dspark | 4734.3 | 423.8 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | TP4 + dspark | 5711.1 | 459.6 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | TP2xPP2 + dspark | 4045.3 | 391.9 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | PP4 + dspark | 3612.1 | 296.6 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | TP2 + dspark | 4733.5 | 425.2 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | TP4 + dspark | 5751.1 | 461.9 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | TP2xPP2 + dspark | 4008.5 | 420.3 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | PP4 + dspark | 3337.0 | 277.0 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | TP2 + dspark | 5217.5 | 427.7 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | TP4 + dspark | 6146.0 | 493.1 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | TP2xPP2 + dspark | 4278.3 | 423.1 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | PP4 + dspark | 3630.7 | 279.3 | 128 | 3da62d4860f7 | True |

#### 4K/128 output validation

- identical prompt token count: 4096
- all available configs identical: 32/32

### 32K/512

| Driver config | Layout | Prefill tok/s | Decode tok/s | Tokens | Out SHA | Prefix OK |
|---|---|---:|---:|---:|---|---|
| stock | TP2 + dspark | 5889.5 | 411.3 | 512 | 2e263b9f2487 | True |
| stock | TP4 + dspark | 2220.1 | 290.1 | 512 | 2e263b9f2487 | True |
| stock | TP2xPP2 + dspark | 6128.1 | 411.9 | 512 | 2e263b9f2487 | True |
| stock | PP4 + dspark | 6208.2 | 283.8 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | TP2 + dspark | 6523.3 | 419.4 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | TP4 + dspark | 2288.1 | 288.5 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | TP2xPP2 + dspark | 6549.9 | 412.7 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | PP4 + dspark | 6561.6 | 290.9 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | TP2 + dspark | 2068.2 | 291.3 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | TP4 + dspark | 1103.6 | 221.1 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | TP2xPP2 + dspark | 2721.0 | 292.7 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | PP4 + dspark | 5940.5 | 288.9 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | TP2 + dspark | 2162.9 | 297.9 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | TP4 + dspark | 1176.8 | 226.1 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | TP2xPP2 + dspark | 2946.8 | 299.4 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | PP4 + dspark | 6275.2 | 286.7 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | TP2 + dspark | 5327.9 | 406.5 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | TP4 + dspark | 7193.6 | 480.2 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | TP2xPP2 + dspark | 6021.4 | 405.8 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | PP4 + dspark | 6422.0 | 290.2 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | TP2 + dspark | 5857.8 | 414.6 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | TP4 + dspark | 7745.9 | 479.5 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | TP2xPP2 + dspark | 6463.7 | 407.5 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | PP4 + dspark | 6788.1 | 287.0 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | TP2 + dspark | 5885.9 | 411.4 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | TP4 + dspark | 8509.6 | 482.1 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | TP2xPP2 + dspark | 6361.2 | 406.1 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | PP4 + dspark | 6413.9 | 289.7 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | TP2 + dspark | 6524.4 | 413.1 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | TP4 + dspark | 9213.6 | 485.6 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | TP2xPP2 + dspark | 6813.6 | 414.4 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | PP4 + dspark | 6817.4 | 291.9 | 512 | 2e263b9f2487 | True |

#### 32K/512 output validation

- identical prompt token count: 32768
- all available configs identical: 32/32

## Strata (built-in suffix drafting, 2 I/O profiles x 8 drivers)

Built-in suffix drafting active (`--spec 4`); `enable_thinking: false`, `temperature=0`, `seed=0`; identical deterministic prompts.

| Driver config | I/O profile | Prefill tok/s | Decode tok/s | Completion tokens | Draft/Accepted | Content chars | Out SHA | Secret |
|---|---|---:|---:|---:|---|---:|---|---|
| stock | 4K/128 | 828.1 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock | 32K/512 | 2453.6 | 47.8 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| stock + gpu_unlock | 4K/128 | 865.8 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock + gpu_unlock | 32K/512 | 2686.2 | 47.7 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| nvdriver P2P off | 4K/128 | 844.5 | 51.5 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P off | 32K/512 | 2581.0 | 47.8 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| nvdriver P2P off + gpu_unlock | 4K/128 | 890.3 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P off + gpu_unlock | 32K/512 | 2827.4 | 47.6 | 512 | 51/7 | 518 | 33c077c1a793 | True |
| nvdriver P2P on | 4K/128 | 833.8 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P on | 32K/512 | 2580.3 | 47.8 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| nvdriver P2P on + gpu_unlock | 4K/128 | 899.8 | 51.4 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P on + gpu_unlock | 32K/512 | 2824.0 | 47.7 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| stock + PCIe P2P | 4K/128 | 822.7 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock + PCIe P2P | 32K/512 | 2471.2 | 47.6 | 512 | 51/7 | 518 | 33c077c1a793 | True |
| stock + PCIe P2P + gpu_unlock | 4K/128 | 871.3 | 51.2 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock + PCIe P2P + gpu_unlock | 32K/512 | 2644.9 | 47.7 | 512 | 51/7 | 518 | 33c077c1a793 | True |

### Strata 4K/128 output validation
- all available configs identical: 8/8; prompt tokens: stock=4128, stock-gpu-unlock=4128, nvdriver-p2p-off=4128, nvdriver-p2p-off-gpu-unlock=4128, nvdriver-p2p-on=4128, nvdriver-p2p-on-gpu-unlock=4128, stock-p2p=4128, stock-p2p-gpu-unlock=4128

### Strata 32K/512 output validation
- all available configs identical: 8/8; prompt tokens: stock=32800, stock-gpu-unlock=32800, nvdriver-p2p-off=32800, nvdriver-p2p-off-gpu-unlock=32800, nvdriver-p2p-on=32800, nvdriver-p2p-on-gpu-unlock=32800, stock-p2p=32800, stock-p2p-gpu-unlock=32800

## Validation summary

ALL CHECKS PASSED: **True**

