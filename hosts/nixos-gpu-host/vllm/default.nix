# Docker runtime for weicj/vLLM-2080Ti-Definitive on nixos-gpu-host.
#
# The upstream launcher is pinned as a flake input and runs from the Nix store.
# Docker receives all four RTX 2080 Ti GPUs through NixOS's generated NVIDIA CDI
# spec; the small vllm-docker wrapper translates the launcher's Docker `--gpus`
# requests into CDI `--device nvidia.com/gpu=<UUID>` arguments so no legacy
# nvidia-container-runtime wrapper is needed.
#
# Topology: GPU0-GPU1 and GPU2-GPU3 are the two NVLink pairs. The default
# TP4 x PP1 layout uses DCP2 with DFlash2/7 (the supported Qwen4 4-GPU
# speculative route in vLLM v0.3.7-post3). NCCL keeps tensor-parallel traffic
# on each NVLink pair where P2P is available and falls back to shared memory
# over the external PCIe switch for cross-pair links; up to 8/4/2 concurrent
# sequences fit at 256K/500K/1M context.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  user = config.local.username;
  # Keep P2P enabled for the two NVLink pairs. The upstream peer check treats
  # the unsupported cross-pair links as a reason to disable P2P globally,
  # which would also turn off NVLink; the local patch only reports the
  # fallback so NCCL uses NVLink within pairs and SHM across pairs.
  vllmRuntime =
    pkgs.runCommand "vllm-2080ti-src-nvlink-p2p" {
      nativeBuildInputs = [pkgs.patch];
    } ''
      cp -r ${inputs.vllm-2080ti-src} "$out"
      chmod -R u+w "$out"
      patch -p1 -d "$out" < ${./launcher-p2p.patch}
      patch -p1 -d "$out" < ${./launcher-ple-gpu.patch}
    '';
  vllmImage = "ghcr.io/weicj/vllm-2080ti-definitive:v0.3.7-post3";
  # v0.3.7-post3 rejects Qwen4 DFlash2 whenever pipeline_parallel_size > 1.
  # These patched files let DFlash2 run with PP by relaying Qwen4 auxiliary
  # hidden states through the PP intermediate tensors and sharing the target
  # input embedding with the draft model on the last PP stage.
  # They are bind-mounted over the base image's files in vllm-docker.
  dflash2Config = ./dflash2-pp/config.py;
  dflash2Model = ./dflash2-pp/model.py;

  modelDir = "/home/${user}/.model/hf/Qwen4-35B-A3B-NVFP4";
  draftDir = "/home/${user}/.model/hf/Qwen4-35B-A3B-Dflash2";
  launcherProfile = "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-1x1M-text-image.env";

  vllmDocker = pkgs.writeShellScriptBin "vllm-docker" ''
    set -euo pipefail

    if [[ "''${1:-}" == "run" || "''${1:-}" == "create" ]]; then
      subcommand="$1"
      shift
      set -- "$subcommand" \
        --mount "type=bind,source=${dflash2Config},target=/usr/local/lib/python3.12/dist-packages/vllm/model_executor/models/config.py,readonly" \
        --mount "type=bind,source=${dflash2Model},target=/usr/local/lib/python3.12/dist-packages/vllm/models/qwen4_exp/nvidia/model.py,readonly" \
        "$@"
    fi

    args=("$@")
    out=()
    i=0
    while (( i < ''${#args[@]} )); do
      arg="''${args[$i]}"
      if [[ "$arg" == "--gpus" || "$arg" == --gpus=* ]]; then
        if [[ "$arg" == "--gpus" ]]; then
          i=$((i + 1))
          spec="''${args[$i]:-}"
        else
          spec="''${arg#--gpus=}"
        fi
        spec="''${spec//\"/}"
        spec="''${spec#device=}"
        IFS=',' read -r -a ids <<< "$spec"
        for id in "''${ids[@]}"; do
          [[ -n "$id" ]] && out+=(--device "nvidia.com/gpu=$id")
        done
      else
        out+=("$arg")
      fi
      i=$((i + 1))
    done

    exec ${pkgs.docker}/bin/docker "''${out[@]}"
  '';

  # The upstream launcher derives its LAN URL with `hostname -I`. Under the
  # minimal systemd PATH that name resolves to inetutils' `hostname`, which
  # does not implement -I and exits with status 3 under `set -e`. Put a
  # compatibility wrapper ahead of it for the launcher's process tree.
  hostnameCompat = pkgs.writeShellScriptBin "hostname" ''
    set -euo pipefail
    if [ "''${1:-}" = "-I" ]; then
      ${pkgs.iproute2}/bin/ip -o -4 addr show scope global \
        | ${pkgs.gawk}/bin/awk '{print $4}' \
        | ${pkgs.coreutils}/bin/cut -d/ -f1 \
        | ${pkgs.coreutils}/bin/tr '\n' ' '
    else
      exec ${pkgs.inetutils}/bin/hostname "$@"
    fi
  '';

  runVllmQwen4 = pkgs.writeShellScriptBin "run-vllm-qwen4" ''
    set -euo pipefail
    export PATH="${hostnameCompat}/bin:/run/current-system/sw/bin:$PATH"

    export VLLM_DOCKER_IMAGE="''${VLLM_DOCKER_IMAGE:-${vllmImage}}"
    export VLLM_DOCKER_COMMAND="''${VLLM_DOCKER_COMMAND:-${vllmDocker}/bin/vllm-docker}"
    export RUNTIME_ROOT="''${RUNTIME_ROOT:-/var/lib/vllm}"
    export LOG_DIR="''${LOG_DIR:-$RUNTIME_ROOT/run-logs}"
    export STATE_FILE="''${STATE_FILE:-$LOG_DIR/start-manager.state}"

    export MODEL_DIR="''${MODEL_DIR:-${modelDir}}"
    export SPECULATIVE_MODEL="''${SPECULATIVE_MODEL:-${draftDir}}"
    export PROFILE="''${PROFILE:-${launcherProfile}}"
    export MODE="''${MODE:-fast}"
    export GPU_DEVICES="''${GPU_DEVICES:-0,1,2,3}"
    export TP_SIZE="''${TP_SIZE:-4}"
    export PP_SIZE="''${PP_SIZE:-1}"
    # 4x RTX 2080 Ti, TP4 x PP1 with DCP2, gives roughly 2x the KV capacity
    # of the old 2x card setup; the default 1M profile keeps two concurrent
    # sequences (MoE scaling) instead of one.
    export MAX_MODEL_LEN="''${MAX_MODEL_LEN:-1048576}"
    export MAX_NUM_SEQS="''${MAX_NUM_SEQS:-2}"
    # The public model API is model-control's unified proxy on :8001 (nginx
    # TLS). vLLM keeps an internal host port so it does not collide with the
    # control panel's nginx listener on :8000.
    export PORT="''${PORT:-9001}"
    export SERVICE_SCOPE="''${SERVICE_SCOPE:-lan}"
    export SERVED_NAME="''${SERVED_NAME:-qwen4-35b-a3b-nvfp4}"
    export START_TIMEOUT="''${START_TIMEOUT:-3600}"
    export HF_ENDPOINT="''${HF_ENDPOINT:-https://hf-mirror.com}"
    # OpenAI clients such as DeepSeek Harness send tools with
    # tool_choice=auto. vLLM rejects those requests unless both auto tool
    # choice and a matching parser are enabled. qwen4 is the parser for the
    # qwen4_moe family; the launcher automatically enables strict tool-output
    # constraints when auto tool choice is on.
    export ENABLE_AUTO_TOOL_CHOICE="''${ENABLE_AUTO_TOOL_CHOICE:-1}"
    export TOOL_CALL_PARSER="''${TOOL_CALL_PARSER:-qwen4}"

    mkdir -p "$RUNTIME_ROOT/run-logs" "$RUNTIME_ROOT/.cache"
    exec ${pkgs.bash}/bin/bash ${vllmRuntime}/launcher.sh --non-interactive "$@"
  '';

  stopVllmQwen4 = pkgs.writeShellScriptBin "stop-vllm-qwen4" ''
    set -euo pipefail
    export PATH="/run/current-system/sw/bin:$PATH"

    RUNTIME_ROOT="''${RUNTIME_ROOT:-/var/lib/vllm}"
    LOG_DIR="''${LOG_DIR:-$RUNTIME_ROOT/run-logs}"
    DOCKER="''${VLLM_DOCKER_COMMAND:-${vllmDocker}/bin/vllm-docker}"
    found=0

    shopt -s nullglob
    for container_file in "$LOG_DIR"/*.pid.container; do
      found=1
      container=$(cat "$container_file")
      if "$DOCKER" container inspect "$container" >/dev/null 2>&1; then
        "$DOCKER" stop --time 30 "$container" >/dev/null 2>&1 || true
        "$DOCKER" rm --force "$container" >/dev/null 2>&1 || true
      fi
      rm -f "$container_file" "''${container_file%.container}" "''${container_file%.container}.token"
    done

    if (( found == 0 )); then
      echo "No managed vLLM containers found under $LOG_DIR."
    else
      echo "Stopped managed vLLM container(s)."
    fi
  '';

  benchVllmQwen4 = pkgs.writeShellScriptBin "bench-vllm-qwen4" ''
    set -euo pipefail
    export PATH="/run/current-system/sw/bin:$PATH"

    MODEL_DIR="''${MODEL_DIR:-${modelDir}}"
    SERVED_NAME="''${SERVED_NAME:-qwen4-35b-a3b-nvfp4}"
    PORT="''${PORT:-9001}"
    VLLM_IMAGE="''${VLLM_DOCKER_IMAGE:-${vllmImage}}"
    RUNTIME_ROOT="''${RUNTIME_ROOT:-/var/lib/vllm}"
    LOG_DIR="''${LOG_DIR:-$RUNTIME_ROOT/run-logs}"
    READ_TIMEOUT="''${BENCH_READ_TIMEOUT:-180}"
    DOCKER="${pkgs.docker}/bin/docker"
    HELPER="${vllmRuntime}/tools/profile_request.py"
    STAMP=$(date +%Y%m%d-%H%M%S)
    OUT="$LOG_DIR/bench-vllm-qwen4-$STAMP.jsonl"

    mkdir -p "$LOG_DIR"
    curl -fsS --max-time 10 "http://127.0.0.1:$PORT/health" >/dev/null || {
      echo "ERROR: vLLM is not healthy at http://127.0.0.1:$PORT; start it with run-vllm-qwen4." >&2
      exit 1
    }
    "$DOCKER" image inspect "$VLLM_IMAGE" >/dev/null 2>&1 || {
      echo "ERROR: Docker image $VLLM_IMAGE is not local; pull it first." >&2
      exit 1
    }

    run_sample() {
      local prompt_tokens=$1
      local gen_tokens=$2
      local label=$3
      local variant=$4
      "$DOCKER" run --rm --network host \
        --user "$(id -u):$(id -g)" \
        --workdir /tmp \
        --env HOME=/tmp \
        --env HF_HOME=/tmp/hf \
        --env HF_HUB_OFFLINE=1 \
        --env TRANSFORMERS_OFFLINE=1 \
        --mount "type=bind,source=$HELPER,target=/tmp/profile_request.py,readonly" \
        --mount "type=bind,source=$MODEL_DIR,target=$MODEL_DIR,readonly" \
        --entrypoint python3 "$VLLM_IMAGE" /tmp/profile_request.py \
        --model-dir "$MODEL_DIR" --served-name "$SERVED_NAME" \
        --base-url "http://127.0.0.1:$PORT/v1" --endpoint completions \
        --prompt-tokens "$prompt_tokens" --gen-tokens "$gen_tokens" \
        --label "$label" --prompt-variant "$variant" --out /dev/null \
        --ignore-eos --repeat-text " 1 2 3 4" --read-timeout "$READ_TIMEOUT"
    }

    parse_result() {
      local result=$1
      printf '%s\n' "$result" |
        jq -er 'select(.prefill_tok_s != null and .decode_tok_s != null) |
          [.prefill_tok_s, .decode_tok_s] | @tsv' ||
        {
          printf '%s\n' "$result" >&2
          echo "ERROR: benchmark helper did not return prefill/decode throughput." >&2
          exit 1
        }
    }

    record() {
      local result=$1
      printf '%s\n' "$result" >> "$OUT"
      printf '%s\n' "$result"
    }

    echo "Warming up with 4K/128..."
    result=$(run_sample 4096 128 "warmup-$STAMP" "warmup-$STAMP")
    record "$result" >/dev/null

    prefill_values=()
    decode_values=()
    for i in 1 2 3; do
      echo "Running 4K/128 sample $i/3..."
      result=$(run_sample 4096 128 "4k-128-$i" "bench-$STAMP-$i")
      record "$result" >/dev/null
      values=$(parse_result "$result")
      IFS=$'\t' read -r prefill decode <<< "$values"
      prefill_values+=("$prefill")
      decode_values+=("$decode")
      echo "  4K/128 sample $i: prefill ''${prefill} tok/s, decode ''${decode} tok/s"
    done

    python3 -c 'import statistics, sys; v = [float(x) for x in sys.argv[1:]]; p = v[:3]; d = v[3:]; print("  4K/128 mean:   prefill %.2f tok/s, decode %.2f tok/s" % (statistics.mean(p), statistics.mean(d))); print("  4K/128 median: prefill %.2f tok/s, decode %.2f tok/s" % (statistics.median(p), statistics.median(d)))' \
      "''${prefill_values[@]}" "''${decode_values[@]}"

    echo "Running 32K/512 sample..."
    result=$(run_sample 32768 512 "32k-512" "long-$STAMP")
    record "$result" >/dev/null
    values=$(parse_result "$result")
    IFS=$'\t' read -r prefill decode <<< "$values"
    echo "  32K/512: prefill ''${prefill} tok/s, decode ''${decode} tok/s"

    echo "Raw JSON results: $OUT"
  '';
in {
  virtualisation.docker.enable = true;
  hardware.nvidia-container-toolkit.enable = true;
  hardware.nvidia-container-toolkit.device-name-strategy = "uuid";

  users.users.${user}.extraGroups = ["docker"];

  systemd.tmpfiles.rules = [
    "d /var/lib/vllm 0755 ${user} users -"
    "d /var/lib/vllm/run-logs 0755 ${user} users -"
    "d /home/${user}/.model 0755 ${user} users -"
    "d /home/${user}/.model/hf 0755 ${user} users -"
    "d /home/${user}/.model/hf-models 0755 ${user} users -"
  ];

  environment.etc."vllm-2080ti".source = vllmRuntime;

  environment.systemPackages = with pkgs; [
    vllmDocker
    runVllmQwen4
    stopVllmQwen4
    benchVllmQwen4
    (python3.withPackages (ps: [ps.huggingface-hub]))
    curl
    jq
  ];
}
