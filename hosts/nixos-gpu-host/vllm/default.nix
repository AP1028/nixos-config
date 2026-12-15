# Docker runtime for weicj/vLLM-2080Ti-Definitive on nixos-gpu-host.
#
# The upstream launcher is pinned as a flake input and runs from the Nix store.
# Docker receives the two GPUs through NixOS's generated NVIDIA CDI spec; the
# small vllm-docker wrapper translates the launcher's Docker `--gpus` requests
# into CDI `--device nvidia.com/gpu=<UUID>` arguments so no legacy
# nvidia-container-runtime wrapper is needed.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  user = config.local.username;
  vllmRuntime = inputs.vllm-2080ti-src;
  vllmImage = "ghcr.io/weicj/vllm-2080ti-definitive:v0.3.5-post7";

  modelDir = "/home/${user}/models/Qwen4-35B-A3B-NVFP4";
  draftDir = "/home/${user}/models/Qwen4-35B-A3B-Dflash2";
  launcherProfile = "2x2080Ti/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-1x1M-text-image.env";

  vllmDocker = pkgs.writeShellScriptBin "vllm-docker" ''
    set -euo pipefail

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

  runVllmQwen4 = pkgs.writeShellScriptBin "run-vllm-qwen4" ''
    set -euo pipefail
    export PATH="/run/current-system/sw/bin:$PATH"

    export VLLM_DOCKER_IMAGE="''${VLLM_DOCKER_IMAGE:-${vllmImage}}"
    export VLLM_DOCKER_COMMAND="''${VLLM_DOCKER_COMMAND:-${vllmDocker}/bin/vllm-docker}"
    export RUNTIME_ROOT="''${RUNTIME_ROOT:-/var/lib/vllm}"
    export LOG_DIR="''${LOG_DIR:-$RUNTIME_ROOT/run-logs}"
    export STATE_FILE="''${STATE_FILE:-$LOG_DIR/start-manager.state}"

    export MODEL_DIR="''${MODEL_DIR:-${modelDir}}"
    export SPECULATIVE_MODEL="''${SPECULATIVE_MODEL:-${draftDir}}"
    export PROFILE="''${PROFILE:-${launcherProfile}}"
    export MODE="''${MODE:-fast}"
    export GPU_DEVICES="''${GPU_DEVICES:-0,1}"
    export TP_SIZE="''${TP_SIZE:-2}"
    export PP_SIZE="''${PP_SIZE:-1}"
    export PORT="''${PORT:-8000}"
    export SERVICE_SCOPE="''${SERVICE_SCOPE:-lan}"
    export SERVED_NAME="''${SERVED_NAME:-qwen4-35b-a3b-nvfp4}"
    export START_TIMEOUT="''${START_TIMEOUT:-3600}"
    export HF_ENDPOINT="''${HF_ENDPOINT:-https://hf-mirror.com}"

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
in {
  virtualisation.docker.enable = true;
  hardware.nvidia-container-toolkit.enable = true;
  hardware.nvidia-container-toolkit.device-name-strategy = "uuid";

  users.users.${user}.extraGroups = ["docker"];

  systemd.tmpfiles.rules = [
    "d /var/lib/vllm 0755 ${user} users -"
    "d /var/lib/vllm/run-logs 0755 ${user} users -"
    "d /home/${user}/models 0755 ${user} users -"
  ];

  environment.etc."vllm-2080ti".source = vllmRuntime;

  environment.systemPackages = with pkgs; [
    vllmDocker
    runVllmQwen4
    stopVllmQwen4
    (python3.withPackages (ps: [ps.huggingface-hub]))
    curl
    jq
  ];
}
