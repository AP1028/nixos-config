# Docker runtime for upstream Strata on nixos-gpu-host.
#
# Strata v0.2.44 ships a ready-made CUDA 13 engine with sm_75 (Turing)
# code. The current model is Qwen3.8-Flash-Next NVFP4 in Strata's own
# data folder, layer-split across all four RTX 2080 Ti cards, prepared for
# 1M context and one request at a time.
{
  config,
  pkgs,
  ...
}: let
  user = config.local.username;
  strataImage = "ghcr.io/niko1221/strata:0.2.44-cuda13";
  containerName = "strata-qwen38";
  dataDir = "/home/${user}/.model/strata/data";
  keyFile = "/home/${user}/.model/strata/api-key";

  runStrataQwen38 = pkgs.writeShellScriptBin "run-strata-qwen38" ''
    set -euo pipefail
    export PATH="/run/wrappers/bin:/run/current-system/sw/bin:$PATH"

    IMAGE="''${STRATA_IMAGE:-${strataImage}}"
    DATA_DIR="''${STRATA_DATA_DIR:-${dataDir}}"
    KEY_FILE="''${STRATA_API_KEY_FILE:-${keyFile}}"
    CONTAINER="''${STRATA_CONTAINER:-${containerName}}"
    PORT="''${PORT:-8080}"
    VISION="''${STRATA_VISION:-off}"
    DOCKER="${pkgs.docker}/bin/docker"
    MODEL_DIR="''${STRATA_MODEL_DIR:-$DATA_DIR/Strata-data/models/Maximilian228--Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata}"
    DENSE_FILE="''${STRATA_DENSE_FILE:-qwen-nvfp4-gptq-dense.gguf}"
    CONFIG_REL="''${STRATA_CONFIG_REL:-install/strata-nvfp4-nvfp4.json}"
    MODEL_CONFIG="$DATA_DIR/$CONFIG_REL"

    "$DOCKER" image inspect "$IMAGE" >/dev/null 2>&1 || {
      echo "ERROR: Docker image $IMAGE is not local; pull it first:" >&2
      echo "  docker pull $IMAGE" >&2
      exit 1
    }

    for file in \
      "pack/dense.bin" \
      "pack/experts.bin" \
      "pack/index.txt" \
      "ple-fp8.gguf" \
      "$DENSE_FILE" \
      "token-embd-bf16.gguf"; do
      [ -f "$MODEL_DIR/$file" ] || {
        echo "ERROR: missing NVFP4 Strata model file: $MODEL_DIR/$file" >&2
        echo "See docs/strata-gpu-host.md (NVFP4 model preparation)." >&2
        exit 1
      }
    done
    [ -f "$MODEL_CONFIG" ] || {
      echo "ERROR: NVFP4 Strata model is not prepared: $MODEL_CONFIG" >&2
      echo "See docs/strata-gpu-host.md (NVFP4 model preparation)." >&2
      exit 1
    }

    mkdir -p "$DATA_DIR"
    if [ ! -s "$KEY_FILE" ]; then
      umask 077
      ${pkgs.python3}/bin/python3 -c 'import secrets; print(secrets.token_hex(24))' > "$KEY_FILE"
      chmod 600 "$KEY_FILE"
    fi

    if "$DOCKER" container inspect "$CONTAINER" >/dev/null 2>&1; then
      echo "ERROR: container $CONTAINER already exists; stop it with stop-strata-qwen38." >&2
      exit 1
    fi

    # A previous run leaves model pages in the page cache. With only about
    # 50 GiB available, the 63 GiB expert arena can stall during allocation;
    # dropping clean caches first made the wrapper start reliably.
    sync
    if [ "$(id -u)" -eq 0 ]; then
      echo 3 >/proc/sys/vm/drop_caches
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo -n sh -c 'echo 3 >/proc/sys/vm/drop_caches'
    else
      echo "WARNING: cannot drop page cache; if startup stalls, run: sudo sh -c 'sync; echo 3 >/proc/sys/vm/drop_caches'" >&2
    fi

    # Launch the Niko Strata server directly from the saved NVFP4 install
    # config.  The upstream entrypoint's launch step tries to rewrite/fetch
    # drafting state and can hang on this offline host; the saved config
    # already has all four GPUs, 1M context/YaRN4, k8v4 KV and the MTP layer.
    "$DOCKER" run -d \
      --name "$CONTAINER" \
      --device nvidia.com/gpu=all \
      -p "0.0.0.0:$PORT:8080" \
      --ulimit memlock=-1:-1 \
      --shm-size 2g \
      --stop-timeout 120 \
      -v "$DATA_DIR:/data" \
      -v "$KEY_FILE:/run/secrets/strata-api-key:ro" \
      -e STRATA_PLE_AUTO_RAM=0 \
      -e STRATA_UPDATE_CHECK=0 \
      --entrypoint /bin/sh \
      "$IMAGE" -c 'exec /opt/strata/terminal/python/bin/python3 /opt/strata/terminal/serve/server.py --engine strata --config "/data/'"$CONFIG_REL"'" --host 0.0.0.0 --port 8080 --api-key "$(cat /run/secrets/strata-api-key)"' >/dev/null
    echo "Started $CONTAINER (Qwen3.8-Flash-Next NVFP4, 4-GPU layer split over GPUs 0-3, 1M context, MTP, vision=$VISION) on port $PORT."
    echo "API key file: $KEY_FILE"
    echo "Follow startup: docker logs -f $CONTAINER"
  '';

  stopStrataQwen38 = pkgs.writeShellScriptBin "stop-strata-qwen38" ''
    set -euo pipefail
    export PATH="/run/current-system/sw/bin:$PATH"

    CONTAINER="''${STRATA_CONTAINER:-${containerName}}"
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
    runStrataQwen38
    stopStrataQwen38
  ];
}
