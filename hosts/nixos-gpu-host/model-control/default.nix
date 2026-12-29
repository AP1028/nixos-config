# Universal model control service for nixos-gpu-host.
#
# One stdlib-only Python process runs two loopback-only listeners:
#   * control panel + management API on 127.0.0.1:8501
#   * unified OpenAI-compatible API proxy on 127.0.0.1:8502
# nginx terminates TLS on the public ports and proxies to them:
#   * https://<host>:8000/  -> control panel + management API
#   * https://<host>:8001/  -> unified model API (streaming enabled)
#
# The service manages the vLLM (Qwen4), Strata (Qwen3.8-Flash-Next NVFP4) and
# NInfer (Qwen3.8-Flash-Next NVFP4) runtimes through their wrapper scripts.
# vLLM listens on loopback/LAN port 9001 internally; Strata and NInfer use
# port 8080 (only one runtime is active at a time); neither is the public API
# endpoint.
# nixos-webapp-vm fronts these ports as /private/model-control/ (Authelia) and
# /api/v1/ (API key), respectively.
{
  config,
  pkgs,
  ...
}: let
  user = config.local.username;
  publicHost = "nixos-gpu-host";

  selfSignedCert =
    pkgs.runCommand "model-control-self-signed-cert" {
      nativeBuildInputs = [pkgs.openssl];
    } ''
      mkdir -p "$out"
      openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
        -keyout "$out/key.pem" \
        -out "$out/cert.pem" \
        -subj "/CN=${publicHost}" \
        -addext "subjectAltName=DNS:${publicHost},DNS:localhost,IP:192.168.3.200,IP:127.0.0.1" \
        >/dev/null 2>&1
    '';

  profiles = [
    {
      id = "qwen4-35b-a3b-nvfp4-256k";
      group = "Qwen4-35B";
      display_name = "Qwen4-35B-A3B NVFP4 256K";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-nvfp4-256k";
      context = "256K";
      max_streams = 8;
      capabilities = ["text" "image" "256K context" "DFlash2" "FP8 KV" "4 GPU" "8 concurrent sequences"];
      description = "Qwen4-35B-A3B NVFP4 through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards (NVLink pairs 0-1 / 2-3; cross-pair traffic over the external PCIe switch), DFlash2 speculative decoding, FP8 KV, 8 × 262,144-token contexts (MoE scaling).";
      note = "MoE scaling profile: 8 concurrent sequences at 256K context (~2.1M KV tokens) using the extra 44 GB VRAM from the two added 2080 Ti cards. Cold start can take several minutes.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-4x262K-text-image.env";
        SERVED_NAME = "qwen4-35b-a3b-nvfp4-256k";
        MAX_MODEL_LEN = "262144";
        MAX_NUM_SEQS = "8";
      };
    }
    {
      id = "qwen4-35b-a3b-nvfp4-500k";
      group = "Qwen4-35B";
      display_name = "Qwen4-35B-A3B NVFP4 500K";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-nvfp4-500k";
      context = "500K";
      max_streams = 4;
      capabilities = ["text" "image" "500K context" "DFlash2" "FP8 KV" "4 GPU" "4 concurrent sequences"];
      description = "Qwen4-35B-A3B NVFP4 through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards, DFlash2 speculative decoding, FP8 KV, 4 × 524,288-token contexts (500K, MoE scaling).";
      note = "MoE scaling profile: 4 concurrent sequences at 500K (524,288-token) context (~2.1M KV tokens) using the extra 44 GB VRAM from the two added 2080 Ti cards. Cold start can take several minutes.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-2x524K-text-image.env";
        SERVED_NAME = "qwen4-35b-a3b-nvfp4-500k";
        MAX_MODEL_LEN = "524288";
        MAX_NUM_SEQS = "4";
      };
    }
    {
      id = "qwen4-35b-a3b-nvfp4-1m";
      group = "Qwen4-35B";
      display_name = "Qwen4-35B-A3B NVFP4 1M";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-nvfp4-1m";
      context = "1M";
      max_streams = 2;
      capabilities = ["text" "image" "1M context" "DFlash2" "FP8 KV" "4 GPU" "2 concurrent sequences"];
      description = "Qwen4-35B-A3B NVFP4 through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards, DFlash2 speculative decoding, FP8 KV, 2 × 1,048,576-token contexts (MoE scaling).";
      note = "MoE scaling profile: 2 concurrent sequences at 1M context (~2.1M KV tokens) using the extra 44 GB VRAM from the two added 2080 Ti cards. Cold start can take several minutes.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-1x1M-text-image.env";
        SERVED_NAME = "qwen4-35b-a3b-nvfp4-1m";
        MAX_MODEL_LEN = "1048576";
        MAX_NUM_SEQS = "2";
      };
    }
    {
      id = "qwen4-35b-a3b-fp8-1m";
      group = "Qwen4-35B";
      display_name = "Qwen4-35B-A3B FP8 1M";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-fp8-1m";
      context = "1M";
      max_streams = 1;
      capabilities = ["text" "image" "1M context" "DFlash2" "FP8 KV" "FP8 weights" "4 GPU" "1 concurrent sequence"];
      description = "Qwen/Qwen4-35B-A3B-FP8 official FP8 checkpoint through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards, DFlash2 speculative decoding, FP8 KV, 1M context.";
      note = "FP8 weights + FP8 KV profile (1M single stream). Uses the shipped 4xT10 FP8 route with MAX_MODEL_LEN=1048576; 2.57M KV tokens fit on the four 22 GB cards with DCP2.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/fp8/dflash2-fp8kv-1x850K-text-image.env";
        MODEL_DIR = "/home/${user}/.model/hf/Qwen/Qwen4-35B-A3B-FP8";
        SERVED_NAME = "qwen4-35b-a3b-fp8-1m";
        MAX_MODEL_LEN = "1048576";
        MAX_NUM_SEQS = "1";
      };
    }
    {
      id = "qwen4-35b-a3b-unbound-nvfp4-256k";
      group = "Qwen4-35B Unbound";
      display_name = "Qwen4-35B-A3B Unbound NVFP4 256K";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-unbound-nvfp4-256k";
      context = "256K";
      max_streams = 8;
      capabilities = ["text" "image" "256K context" "DFlash2" "FP8 KV" "4 GPU" "8 concurrent sequences"];
      description = "nokeepai/Qwen4-35B-A3B-Unbound-NVFP4 v1.4 through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards, DFlash2 speculative decoding, FP8 KV, 8 × 262,144-token contexts (MoE scaling).";
      note = "MoE scaling profile: 8 concurrent sequences at 256K context (~2.1M KV tokens). Uses the Marlin MoE backend (VLLM_SM75_PREFER_HUMMING=0) and the same DFlash2 draft as the base Qwen4 profiles. Cold start can take several minutes.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-4x262K-text-image.env";
        MODEL_DIR = "/home/${user}/.model/hf/Qwen4-35B-A3B-Unbound-NVFP4";
        SERVED_NAME = "qwen4-35b-a3b-unbound-nvfp4-256k";
        MAX_MODEL_LEN = "262144";
        MAX_NUM_SEQS = "8";
        VLLM_SM75_PREFER_HUMMING = "0";
      };
    }
    {
      id = "qwen4-35b-a3b-unbound-nvfp4-500k";
      group = "Qwen4-35B Unbound";
      display_name = "Qwen4-35B-A3B Unbound NVFP4 500K";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-unbound-nvfp4-500k";
      context = "500K";
      max_streams = 4;
      capabilities = ["text" "image" "500K context" "DFlash2" "FP8 KV" "4 GPU" "4 concurrent sequences"];
      description = "nokeepai/Qwen4-35B-A3B-Unbound-NVFP4 v1.4 through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards, DFlash2 speculative decoding, FP8 KV, 4 × 524,288-token contexts (MoE scaling).";
      note = "MoE scaling profile: 4 concurrent sequences at 500K (524,288-token) context (~2.1M KV tokens). Uses the Marlin MoE backend (VLLM_SM75_PREFER_HUMMING=0) and the same DFlash2 draft as the base Qwen4 profiles. Cold start can take several minutes.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-2x524K-text-image.env";
        MODEL_DIR = "/home/${user}/.model/hf/Qwen4-35B-A3B-Unbound-NVFP4";
        SERVED_NAME = "qwen4-35b-a3b-unbound-nvfp4-500k";
        MAX_MODEL_LEN = "524288";
        MAX_NUM_SEQS = "4";
        VLLM_SM75_PREFER_HUMMING = "0";
      };
    }
    {
      id = "qwen4-35b-a3b-unbound-nvfp4-1m";
      group = "Qwen4-35B Unbound";
      display_name = "Qwen4-35B-A3B Unbound NVFP4 1M";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-unbound-nvfp4-1m";
      context = "1M";
      max_streams = 2;
      capabilities = ["text" "image" "1M context" "DFlash2" "FP8 KV" "4 GPU" "2 concurrent sequences"];
      description = "nokeepai/Qwen4-35B-A3B-Unbound-NVFP4 v1.4 through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards, DFlash2 speculative decoding, FP8 KV, 2 × 1,048,576-token contexts (MoE scaling).";
      note = "MoE scaling profile: 2 concurrent sequences at 1M context (~2.1M KV tokens). Uses the Marlin MoE backend (VLLM_SM75_PREFER_HUMMING=0) and the same DFlash2 draft as the base Qwen4 profiles. Cold start can take several minutes.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-1x1M-text-image.env";
        MODEL_DIR = "/home/${user}/.model/hf/Qwen4-35B-A3B-Unbound-NVFP4";
        SERVED_NAME = "qwen4-35b-a3b-unbound-nvfp4-1m";
        MAX_MODEL_LEN = "1048576";
        MAX_NUM_SEQS = "2";
        VLLM_SM75_PREFER_HUMMING = "0";
      };
    }
    {
      id = "qwen4-35b-a3b-unbound-fp8-1m";
      group = "Qwen4-35B Unbound";
      display_name = "Qwen4-35B-A3B Unbound FP8 1M";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-unbound-fp8-1m";
      context = "1M";
      max_streams = 1;
      capabilities = ["text" "image" "1M context" "DFlash2" "FP8 KV" "FP8 weights" "4 GPU" "1 concurrent sequence"];
      description = "nokeepai/Qwen4-35B-A3B-Unbound-FP8 through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 × PP=1 with DCP2 across four RTX 2080 Ti cards, DFlash2 speculative decoding, FP8 KV, 1M context.";
      note = "Unbound FP8 weights + FP8 KV profile (1M single stream). Uses the shipped 4xT10 FP8 route with MAX_MODEL_LEN=1048576 and the same DFlash2 draft as the base Qwen4 profiles.";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        PROFILE = "4xT10/qwen4-35b-a3b/fp8/dflash2-fp8kv-1x850K-text-image.env";
        MODEL_DIR = "/home/${user}/.model/hf/nokeepai/Qwen4-35B-A3B-Unbound-FP8";
        SERVED_NAME = "qwen4-35b-a3b-unbound-fp8-1m";
        MAX_MODEL_LEN = "1048576";
        MAX_NUM_SEQS = "1";
        VLLM_SM75_PREFER_HUMMING = "0";
      };
    }
    {
      id = "qwen3.8-flash-next-nvfp4-strata";
      group = "Qwen3.8-Flash-Next";
      display_name = "Qwen3.8-Flash-Next NVFP4 (Strata)";
      runtime = "strata";
      served_name = "qwen3.8-flash-next-nvfp4-strata";
      backend_model = "qwen3.8-flash-next-nvfp4-nvfp4";
      context = "1M";
      capabilities = ["text" "1M context" "NVFP4" "Turing sm_75" "4 GPU"];
      description = "128 GB NVFP4 pack served by upstream Strata v0.2.44 on CUDA 13, layer-split across all four RTX 2080 Ti 22 GB cards (GPU 0-3), 1M context with YaRN, one request at a time.";
      note = "Default profile. Startup takes about 100–150 s after the wrapper drops page cache; the Strata API key is injected by model-control. Uses all four GPUs via a Strata layer split; the 1M-context run config lives in strata-data.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
    }
    {
      id = "qwen3.8-flash-next-nvfp4-vision-strata";
      group = "Qwen3.8-Flash-Next";
      display_name = "Qwen3.8-Flash-Next NVFP4 Vision (Strata)";
      runtime = "strata";
      served_name = "qwen3.8-flash-next-nvfp4-vision-strata";
      backend_model = "qwen3.8-flash-next-nvfp4-nvfp4";
      context = "1M";
      capabilities = ["text" "image" "1M context" "NVFP4" "Turing sm_75" "CPU vision" "4 GPU"];
      description = "Same Qwen3.8-Flash-Next NVFP4 pack and 1M context across all four RTX 2080 Ti cards, with Strata's 0.9 GB vision encoder running on the CPU (no extra VRAM).";
      note = "Pictures are encoded on the host CPU (about 3 s per 300-token picture on 8 cores; this host has 48 threads). Uses a separate 4-GPU Strata data dir from the text-only profile.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
      env = {
        STRATA_VISION = "cpu";
        STRATA_DATA_DIR = "/home/${user}/.model/strata/vision-data";
      };
    }
    {
      id = "qwen3.8-flash-next-nvfp4-ninfer";
      group = "Qwen3.8-Flash-Next";
      display_name = "Qwen3.8-Flash-Next NVFP4 (NInfer)";
      runtime = "ninfer";
      served_name = "qwen3.8-flash-next-nvfp4-ninfer";
      backend_model = "qwen3.8-flash-next-nvfp4";
      context = "1M";
      capabilities = ["text" "1M context" "NVFP4" "FP8 KV" "MTP" "Turing sm_75" "4 GPU" "text only"];
      description = "Qwen3.8-Flash-Next NVFP4 converted to the NInfer artifact served by NInfer across all four RTX 2080 Ti cards (4-stage pipeline, device experts), FP8 KV cache, 1M context with YaRN, converted MTP head, one request at a time.";
      note = "NInfer runtime. The converted 123 GiB artifact lives at /home/${user}/.model/ninfer/qwen38-flash-next-nvfp4.ninfer. It loads all four GPUs and uses a 13.4 GiB pinned host KV cache plus device-resident experts; startup is about 30 s when page cache is warm.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
    }
    {
      id = "qwen3.8-flash-next-nvfp4-vision-ninfer";
      group = "Qwen3.8-Flash-Next";
      display_name = "Qwen3.8-Flash-Next NVFP4 Vision (NInfer)";
      runtime = "ninfer";
      served_name = "qwen3.8-flash-next-nvfp4-vision-ninfer";
      backend_model = "qwen3.8-flash-next-nvfp4";
      context = "1M";
      capabilities = ["text" "image" "1M context" "NVFP4" "FP8 KV" "MTP" "Turing sm_75" "4 GPU" "overlay vision"];
      description = "Same Qwen3.8-Flash-Next NVFP4 NInfer artifact across all four RTX 2080 Ti cards, 1M context with YaRN, FP8 KV, converted MTP head, and the converted BF16 vision tower enabled with overlay residency (host-pinned window; no CPU vision path on Qwen3.8).";
      note = "NInfer vision profile: the 0.9 GB BF16 vision tower is streamed from a host-pinned overlay window per image. Uses the same 123 GiB artifact and device-resident experts as the text NInfer profile.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
      env = {
        NINFER_VISION = "1";
        NINFER_VISION_RESIDENCY = "overlay";
      };
    }
    {
      id = "qwen3.8-flash-next-uncensored-nvfp4-strata";
      group = "Qwen3.8-Flash-Next Uncensored";
      display_name = "Qwen3.8-Flash-Next Uncensored NVFP4 (Strata)";
      runtime = "strata";
      served_name = "qwen3.8-flash-next-uncensored-nvfp4-strata";
      backend_model = "qwen3.8-flash-next-uncensored-nvfp4";
      context = "1M";
      capabilities = ["text" "1M context" "NVFP4" "Turing sm_75" "4 GPU"];
      description = "OrcaRouter/Qwen3.8-Flash-Next-Uncensored NVFP4 GPTQ Strata pack (Maximilian228) served by upstream Strata v0.2.44 on CUDA 13, layer-split across all four RTX 2080 Ti cards, 1M context with YaRN, one request at a time.";
      note = "Uncensored/tuned counterpart of the stock Qwen3.8-Flash-Next Strata profile; 1M context, MTP enabled, k8v4 KV.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
      env = {
        STRATA_CONFIG_REL = "install/strata-nvfp4-uncensored.json";
        STRATA_MODEL_DIR = "/home/${user}/.model/strata/data/Strata-data/models/Maximilian228/OrcaRouter-Qwen3.8-Flash-Next-Uncensored-NVFP4-GPTQ-Strata";
        STRATA_DENSE_FILE = "orca-nvfp4-dense.gguf";
      };
    }
    {
      id = "qwen3.8-flash-next-uncensored-nvfp4-vision-strata";
      group = "Qwen3.8-Flash-Next Uncensored";
      display_name = "Qwen3.8-Flash-Next Uncensored NVFP4 Vision (Strata)";
      runtime = "strata";
      served_name = "qwen3.8-flash-next-uncensored-nvfp4-vision-strata";
      backend_model = "qwen3.8-flash-next-uncensored-nvfp4";
      context = "1M";
      capabilities = ["text" "image" "1M context" "NVFP4" "Turing sm_75" "CPU vision" "4 GPU"];
      description = "Same OrcaRouter Qwen3.8-Flash-Next Uncensored NVFP4 Strata pack and 1M context, with Strata's vision encoder running on CPU.";
      note = "Uncensored vision counterpart: CPU vision encoder, int8 KV, 1M context.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
      env = {
        STRATA_CONFIG_REL = "install/strata-nvfp4-uncensored-vision.json";
        STRATA_MODEL_DIR = "/home/${user}/.model/strata/data/Strata-data/models/Maximilian228/OrcaRouter-Qwen3.8-Flash-Next-Uncensored-NVFP4-GPTQ-Strata";
        STRATA_DENSE_FILE = "orca-nvfp4-dense.gguf";
        STRATA_VISION = "cpu";
      };
    }
    {
      id = "qwen3.8-flash-next-uncensored-nvfp4-ninfer";
      group = "Qwen3.8-Flash-Next Uncensored";
      display_name = "Qwen3.8-Flash-Next Uncensored NVFP4 (NInfer)";
      runtime = "ninfer";
      served_name = "qwen3.8-flash-next-uncensored-nvfp4-ninfer";
      backend_model = "qwen3.8-flash-next-uncensored-nvfp4";
      context = "1M";
      capabilities = ["text" "1M context" "NVFP4" "FP8 KV" "MTP" "Turing sm_75" "4 GPU" "text only"];
      description = "OrcaRouter/Qwen3.8-Flash-Next-Uncensored NVFP4 converted to the NInfer artifact, 4-stage pipeline across four RTX 2080 Ti cards, FP8 KV, 1M context with YaRN, MTP head.";
      note = "Uncensored NInfer text profile; converted from the OrcaRouter ModelOpt NVFP4 checkpoint, artifact under ~/.model/ninfer.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
      env = {
        NINFER_ARTIFACT = "qwen38-flash-next-uncensored-nvfp4.ninfer";
        NINFER_MODEL_ID = "qwen3.8-flash-next-uncensored-nvfp4";
      };
    }
    {
      id = "qwen3.8-flash-next-uncensored-nvfp4-vision-ninfer";
      group = "Qwen3.8-Flash-Next Uncensored";
      display_name = "Qwen3.8-Flash-Next Uncensored NVFP4 Vision (NInfer)";
      runtime = "ninfer";
      served_name = "qwen3.8-flash-next-uncensored-nvfp4-vision-ninfer";
      backend_model = "qwen3.8-flash-next-uncensored-nvfp4";
      context = "1M";
      capabilities = ["text" "image" "1M context" "NVFP4" "FP8 KV" "MTP" "Turing sm_75" "4 GPU" "overlay vision"];
      description = "Same OrcaRouter Qwen3.8-Flash-Next Uncensored NVFP4 NInfer artifact with the converted BF16 vision tower enabled (overlay residency), 1M context, FP8 KV, MTP.";
      note = "Uncensored NInfer vision profile; host-pinned overlay vision window, shared artifact with the text NInfer profile.";
      start_timeout_s = 1200;
      stop_timeout_s = 240;
      env = {
        NINFER_ARTIFACT = "qwen38-flash-next-uncensored-nvfp4.ninfer";
        NINFER_MODEL_ID = "qwen3.8-flash-next-uncensored-nvfp4";
        NINFER_VISION = "1";
        NINFER_VISION_RESIDENCY = "overlay";
      };
    }
    {
      id = "qwen4-35b-a3b-nsfw-nvfp4";
      group = "Roleplay";
      display_name = "Qwen4-35B-A3B NSFW NVFP4";
      runtime = "vllm";
      served_name = "qwen4-35b-a3b-nsfw-nvfp4";
      context = "1M";
      capabilities = ["text" "1M context" "NVFP4" "compressed-tensors" "FP8 KV" "4 GPU"];
      description = "Dongfangshuo-Qwen4-35B-A3B-NSFW-v1-GGUF nvfp4 checkpoint (compressed-tensors nvfp4-pack-quantized) through weicj/vLLM-2080Ti-Definitive v0.3.7-post3, TP=4 x PP=1 across four RTX 2080 Ti cards, FP8 KV, no speculative draft; weights stay on GPU while the PLE/ngram table is offloaded to pinned host RAM.";
      note = "All model weights stay in VRAM with no weight offload; the 38.15 GiB PLE/ngram embedding table is pinned in host RAM (9.54 GiB per rank), leaving 12.92 GiB/GPU for FP8 KV and the full 1M context (2.08M-token KV capacity).";
      start_timeout_s = 3600;
      stop_timeout_s = 240;
      env = {
        PORT = "9001";
        GPU_DEVICES = "0,1,2,3";
        TP_SIZE = "4";
        PP_SIZE = "1";
        MODEL_DIR = "/home/${user}/.model/hf-models/dongfangshuo/Dongfangshuo-Qwen4-35B-A3B-NSFW-v1-GGUF/nvfp4";
        PROFILE_FILE = "${../vllm/profiles/qwen4-nsfw.env}";
        SERVED_NAME = "qwen4-35b-a3b-nsfw-nvfp4";
        MAX_MODEL_LEN = "1048576";
        MAX_NUM_SEQS = "1";
      };
    }
    {
      id = "qwen3.8-flash-next-nsfw-iq3xxs";
      group = "Roleplay";
      display_name = "Qwen3.8-Flash-Next NSFW IQ3_XXS";
      runtime = "llama";
      served_name = "qwen3.8-flash-next-nsfw-iq3xxs";
      context = "256K";
      capabilities = ["text" "256K context" "GGUF IQ3_XXS" "llama.cpp" "4 GPU"];
      description = "Dongfangshuo Qwen3.8-Flash-Next NSFW IQ3_XXS GGUF served by llama.cpp CUDA across all four RTX 2080 Ti cards with layer split and Q8_0 KV cache, full 262144-token context.";
      note = "llama.cpp runtime; the two IQ3_XXS shards are passed as one split GGUF to llama-server. (This repo's shard layout is not the separate-PLE-shard layout expected by the experimental vLLM FlashNext GGUF loader.)";
      start_timeout_s = 1200;
      stop_timeout_s = 60;
      env = {
        PORT = "9002";
        LLAMA_MODEL = "/home/${user}/.model/hf-models/dongfangshuo/Dongfangshuo-Qwen3.8-Flash-Next-NSFW/IQ3_XXS/Dongfangshuo-Qwen3.8-Flash-Next-NSFW-IQ3_XXS-00001-of-00002.gguf";
        LLAMA_ALIAS = "qwen3.8-flash-next-nsfw-iq3xxs";
        LLAMA_CTX = "262144";
        LLAMA_CTK = "q8_0";
        LLAMA_CTV = "q8_0";
        LLAMA_THREADS = "8";
      };
    }
    {
      id = "gemma4-e4b-nsfw-q8";
      group = "Roleplay";
      display_name = "Gemma4 E4B NSFW Q8_0";
      runtime = "llama";
      served_name = "gemma4-e4b-nsfw-q8";
      context = "128K";
      capabilities = ["text" "128K context" "GGUF Q8_0" "llama.cpp" "4 GPU"];
      description = "shennguyen/gemma4-e4b-nsfw-rp Q8_0 GGUF served by llama.cpp CUDA across all four RTX 2080 Ti cards with layer split, full 131072-token context.";
      note = "llama.cpp runtime; layer split across GPUs 0-3 (llama.cpp has no tensor parallel).";
      start_timeout_s = 900;
      stop_timeout_s = 60;
      env = {
        PORT = "9002";
        LLAMA_MODEL = "/home/${user}/.model/hf-models/shennguyen/gemma4-e4b-nsfw-rp/gemma4-e4b-nsfw-Q8_0.gguf";
        LLAMA_ALIAS = "gemma4-e4b-nsfw-q8";
        LLAMA_CTX = "131072";
        LLAMA_THREADS = "8";
      };
    }
    {
      id = "qwen4-35b-a3b-mileone-iq4xs";
      group = "Roleplay";
      display_name = "Qwen4-35B-A3B MileOne IQ4_XS";
      runtime = "llama";
      served_name = "qwen4-35b-a3b-mileone-iq4xs";
      context = "1M";
      capabilities = ["text" "1M context" "GGUF IQ4_XS" "llama.cpp" "4 GPU"];
      description = "MileOne-RP-Qwen4-35B-A3B IQ4_XS GGUF served by llama.cpp CUDA across all four RTX 2080 Ti cards with layer split and Q8_0 KV cache, 1M context.";
      note = "llama.cpp runtime; layer split across GPUs 0-3; Q8_0 KV cache to fit 1M context in VRAM.";
      start_timeout_s = 1200;
      stop_timeout_s = 60;
      env = {
        PORT = "9002";
        LLAMA_MODEL = "/home/${user}/.model/hf-models/milemileman/MileOne-RP-Qwen4-35B-A3B/MileOne-Qwen4-35B-A3B-IQ4_XS.gguf";
        LLAMA_ALIAS = "qwen4-35b-a3b-mileone-iq4xs";
        LLAMA_CTX = "1048576";
        LLAMA_CTK = "q8_0";
        LLAMA_CTV = "q8_0";
        LLAMA_THREADS = "8";
      };
    }
    {
      id = "qwen4-35b-a3b-styletune-q8";
      group = "Roleplay";
      display_name = "Qwen4-35B-A3B StyleTune Q8_0";
      runtime = "llama";
      served_name = "qwen4-35b-a3b-styletune-q8";
      context = "1M";
      capabilities = ["text" "1M context" "GGUF Q8_0" "llama.cpp" "4 GPU"];
      description = "mradermacher Qwen4-35B-A3B-StyleTune-GGUF Q8_0 served by llama.cpp CUDA across all four RTX 2080 Ti cards with layer split and Q8_0 KV cache, 1M context.";
      note = "llama.cpp runtime; layer split across GPUs 0-3; Q8_0 KV cache.";
      start_timeout_s = 1200;
      stop_timeout_s = 60;
      env = {
        PORT = "9002";
        LLAMA_MODEL = "/home/${user}/.model/hf-models/mradermacher/Qwen4-35B-A3B-StyleTune-GGUF/Qwen4-35B-A3B-StyleTune.Q8_0.gguf";
        LLAMA_ALIAS = "qwen4-35b-a3b-styletune-q8";
        LLAMA_CTX = "1048576";
        LLAMA_CTK = "q8_0";
        LLAMA_CTV = "q8_0";
        LLAMA_THREADS = "8";
      };
    }
  ];

  runtimeConfigs = {
    strata = {
      kind = "strata";
      label = "Strata";
      description = "Strata v0.2.44, upstream CUDA 13 container (Turing sm_75)";
      start_command = ["/run/current-system/sw/bin/run-strata-qwen38"];
      stop_command = ["/run/current-system/sw/bin/stop-strata-qwen38"];
      health_url = "http://127.0.0.1:8080/health";
      api_base = "http://127.0.0.1:8080";
      container = "strata-qwen38";
      backend_key_file = "/home/${user}/.model/strata/api-key";
      stop_timeout_s = 240;
    };
    ninfer = {
      kind = "ninfer";
      label = "NInfer";
      description = "NInfer CUDA 13 container, Qwen3.8-Flash-Next NVFP4, FP8 KV, 1M, 4-GPU pipeline";
      start_command = ["/run/current-system/sw/bin/run-ninfer-qwen38"];
      stop_command = ["/run/current-system/sw/bin/stop-ninfer-qwen38"];
      health_url = "http://127.0.0.1:8080/v1/models";
      api_base = "http://127.0.0.1:8080";
      container = "ninfer-qwen38";
      stop_timeout_s = 240;
    };
    vllm = {
      kind = "vllm";
      label = "vLLM";
      description = "weicj/vLLM-2080Ti-Definitive v0.3.7-post3 on the pinned CUDA/GPU stack";
      start_command = ["/run/current-system/sw/bin/run-vllm-qwen4"];
      stop_command = ["/run/current-system/sw/bin/stop-vllm-qwen4"];
      health_url = "http://127.0.0.1:9001/health";
      api_base = "http://127.0.0.1:9001";
      log_glob = "/var/lib/vllm/run-logs/vllm-*.log";
      stop_timeout_s = 240;
    };
    llama = {
      kind = "llama";
      label = "llama.cpp";
      description = "llama.cpp CUDA 12.8 build (Turing sm_75), 4-GPU layer split";
      start_command = ["/run/current-system/sw/bin/run-llama-server"];
      stop_command = ["/run/current-system/sw/bin/stop-llama-server"];
      health_url = "http://127.0.0.1:9002/health";
      api_base = "http://127.0.0.1:9002";
      pid_file = "/var/lib/llama-cpp/llama-server.pid";
      log_path = "/var/lib/llama-cpp/llama.log";
      stop_timeout_s = 60;
    };
  };

  configFile = pkgs.writeText "model-control-config.json" (builtins.toJSON {
    hostname = publicHost;
    control_host = "127.0.0.1";
    control_port = 8501;
    api_host = "127.0.0.1";
    api_port = 8502;
    public_control_port = 8000;
    public_api_port = 8001;
    webapp_control_path = "/private/model-control/";
    webapp_api_path = "/api/v1";
    state_dir = "/var/lib/model-control";
    auto_start = true;
    default_profile = "qwen3.8-flash-next-nvfp4-strata";
    gpu_free_threshold_mib = 2048;
    gpu_free_timeout_s = 90;
    proxy_timeout_s = 1800;
    ca_cert_path = "${selfSignedCert}/cert.pem";
    profiles = profiles;
    runtimes = runtimeConfigs;
  });

  appDir = pkgs.runCommandLocal "model-control-app" {} ''
    mkdir -p "$out/web"
    cp ${./model_control.py} "$out/model_control.py"
    cp ${./manager.py} "$out/manager.py"
    cp ${./runtimes.py} "$out/runtimes.py"
    cp ${./web/index.html} "$out/web/index.html"
    cp ${./web/style.css} "$out/web/style.css"
    cp ${./web/app.js} "$out/web/app.js"
    cp ${./web/favicon.svg} "$out/web/favicon.svg"
    cp ${configFile} "$out/config.json"
  '';
in {
  networking.firewall.allowedTCPPorts = [8000 8001];

  systemd.services.model-control = {
    description = "Universal model control service and unified API proxy (gpu-host)";
    wantedBy = ["multi-user.target"];
    after = ["network-online.target" "docker.service"];
    wants = ["network-online.target" "docker.service"];
    serviceConfig = {
      Type = "simple";
      User = user;
      Group = "users";
      WorkingDirectory = "/var/lib/model-control";
      StateDirectory = "model-control";
      # nvdriver exposes /dev/nvidia* and refreshes the CDI spec after its
      # bind units run, several seconds after boot. Wait for both nvidia-smi
      # and the CDI spec before the manager probes GPUs and auto-starts the
      # desired profile; otherwise the boot auto-start fails with "Driver Not
      # Loaded" and stays idle until a manual switch.
      ExecStartPre = "${pkgs.bash}/bin/bash -c 'for i in $(seq 1 120); do if /run/current-system/sw/bin/nvidia-smi -L >/dev/null 2>&1 && [ -s /run/cdi/nvidia-container-toolkit.json ]; then exit 0; fi; ${pkgs.coreutils}/bin/sleep 1; done; echo \"model-control: NVIDIA driver/CDI not ready after 120s\" >&2; exit 1'";
      TimeoutStartSec = 180;
      ExecStart = "${pkgs.python3}/bin/python3 ${appDir}/model_control.py";
      Restart = "always";
      RestartSec = 3;
      TimeoutStopSec = 20;
      Environment = [
        "PYTHONUNBUFFERED=1"
        "PYTHONDONTWRITEBYTECODE=1"
        "PATH=/run/wrappers/bin:/run/current-system/sw/bin"
      ];
    };
  };

  services.nginx = {
    enable = true;
    recommendedProxySettings = true;

    virtualHosts."model-control" = {
      default = true;
      addSSL = true;
      listen = [
        {
          addr = "0.0.0.0";
          port = 8000;
          ssl = true;
        }
      ];
      sslCertificate = "${selfSignedCert}/cert.pem";
      sslCertificateKey = "${selfSignedCert}/key.pem";
      locations."/" = {
        proxyPass = "http://127.0.0.1:8501";
        extraConfig = ''
          proxy_read_timeout 300s;
        '';
      };
    };

    virtualHosts."model-api" = {
      addSSL = true;
      listen = [
        {
          addr = "0.0.0.0";
          port = 8001;
          ssl = true;
        }
      ];
      sslCertificate = "${selfSignedCert}/cert.pem";
      sslCertificateKey = "${selfSignedCert}/key.pem";
      locations."/" = {
        proxyPass = "http://127.0.0.1:8502";
        extraConfig = ''
          proxy_http_version 1.1;
          # OpenAI streaming (SSE) must pass through unbuffered.
          proxy_buffering off;
          proxy_read_timeout 1800s;
          proxy_send_timeout 1800s;
          client_max_body_size 512m;
        '';
      };
    };
  };

  # Start nginx only after the manager so 502s are avoided during boot.
  systemd.services.nginx = {
    after = ["model-control.service"];
    wants = ["model-control.service"];
  };
}
