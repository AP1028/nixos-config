# NInfer runtime for Qwen3.8-Flash-Next NVFP4 on nixos-gpu-host.
#
# Runs the converted NInfer artifact across all four RTX 2080 Ti cards with
# FP8 KV cache and the converted MTP head, 1M context (YaRN factor 4), and
# device-resident routed experts. model-control stops/removes the container
# through stop-ninfer-qwen38 when switching to another runtime/profile.
{
  config,
  pkgs,
  ...
}: let
  user = config.local.username;
  ninferImage = "ghcr.nju.edu.cn/iamwavecut/ninfer-all:cuda13.4";
  containerName = "ninfer-qwen38";
  modelDir = "/home/${user}/.model/ninfer";
  artifactName = "qwen38-flash-next-nvfp4.ninfer";

  runNinferQwen38 = pkgs.writeShellScriptBin "run-ninfer-qwen38" ''
    set -euo pipefail
    export PATH="/run/wrappers/bin:/run/current-system/sw/bin:$PATH"

    IMAGE="''${NINFER_IMAGE:-${ninferImage}}"
    MODEL_DIR="''${NINFER_MODEL_DIR:-${modelDir}}"
    ARTIFACT="$MODEL_DIR/''${NINFER_ARTIFACT:-${artifactName}}"
    MODEL_ID="''${NINFER_MODEL_ID:-qwen3.8-flash-next-nvfp4}"
    CONTAINER="''${NINFER_CONTAINER:-${containerName}}"
    PORT="''${PORT:-8080}"
    VISION="''${NINFER_VISION:-}"
    VISION_RESIDENCY="''${NINFER_VISION_RESIDENCY:-overlay}"
    DOCKER="${pkgs.docker}/bin/docker"

    "$DOCKER" image inspect "$IMAGE" >/dev/null 2>&1 || {
      echo "ERROR: Docker image $IMAGE is not local; pull it first." >&2
      exit 1
    }
    [ -f "$ARTIFACT" ] || {
      echo "ERROR: missing NInfer artifact: $ARTIFACT" >&2
      exit 1
    }
    if "$DOCKER" container inspect "$CONTAINER" >/dev/null 2>&1; then
      echo "ERROR: container $CONTAINER already exists; stop it with stop-ninfer-qwen38." >&2
      exit 1
    fi

    extra_args=()
    if [ -n "$VISION" ] && [ "$VISION" != "0" ]; then
      extra_args+=(--vision --vision-residency "$VISION_RESIDENCY")
    fi

    "$DOCKER" run -d \
      --name "$CONTAINER" \
      --network host \
      --device nvidia.com/gpu=all \
      --ulimit memlock=-1:-1 \
      --shm-size 2g \
      --stop-timeout 120 \
      -e NINFER_HOST=127.0.0.1 \
      -e NINFER_PORT="$PORT" \
      -v "$MODEL_DIR:/models:ro" \
      "$IMAGE" serve "/models/$(basename "$ARTIFACT")" \
        --model-id "$MODEL_ID" \
        --max-context 1048576 \
        --rope-yarn \
        --kv-dtype fp8 \
        --devices 0,1,2,3 \
        --expert-residency device \
        --kv-resident 32768 \
        --ngram-residency disk \
        --max-concurrency 1 "''${extra_args[@]}" >/dev/null
    echo "Started $CONTAINER ($MODEL_ID NInfer, 4-GPU device experts, FP8 KV, MTP, 1M context, vision=${VISION:-off}) on port $PORT."
    echo "Follow startup: docker logs -f $CONTAINER"
  '';

  stopNinferQwen38 = pkgs.writeShellScriptBin "stop-ninfer-qwen38" ''
    set -euo pipefail
    export PATH="/run/current-system/sw/bin:$PATH"

    CONTAINER="''${NINFER_CONTAINER:-${containerName}}"
    DOCKER="${pkgs.docker}/bin/docker"

    if "$DOCKER" container inspect "$CONTAINER" >/dev/null 2>&1; then
      "$DOCKER" stop --time 120 "$CONTAINER" >/dev/null 2>&1 || true
      "$DOCKER" rm --force "$CONTAINER" >/dev/null 2>&1 || true
      echo "Stopped $CONTAINER."
    else
      echo "No container named $CONTAINER."
    fi
  '';
in {
  environment.systemPackages = with pkgs; [
    runNinferQwen38
    stopNinferQwen38
  ];
}
