# Docker runtime for upstream Strata on nixos-gpu-host.
#
# Strata v0.2.32 ships a ready-made CUDA 13 engine with sm_75 (Turing)
# code. The model is mounted read-only from the host; Strata writes its
# prepared pack and state under /data in a persistent host directory.
{
  config,
  pkgs,
  ...
}: let
  user = config.local.username;
  strataImage = "ghcr.io/niko1221/strata:0.2.32-cuda13";
  containerName = "strata-qwen38";
  modelDir = "/home/${user}/models/qwen38-iq3_xxs";
  dataDir = "/home/${user}/models/strata-data";
  keyFile = "/home/${user}/models/strata-api-key";

  runStrataQwen38 = pkgs.writeShellScriptBin "run-strata-qwen38" ''
    set -euo pipefail
    export PATH="/run/current-system/sw/bin:$PATH"

    IMAGE="''${STRATA_IMAGE:-${strataImage}}"
    MODEL_DIR="''${STRATA_MODEL_DIR:-${modelDir}}"
    DATA_DIR="''${STRATA_DATA_DIR:-${dataDir}}"
    KEY_FILE="''${STRATA_API_KEY_FILE:-${keyFile}}"
    CONTAINER="''${STRATA_CONTAINER:-${containerName}}"
    PORT="''${PORT:-8080}"
    DOCKER="${pkgs.docker}/bin/docker"

    "$DOCKER" image inspect "$IMAGE" >/dev/null 2>&1 || {
      echo "ERROR: Docker image $IMAGE is not local; pull it first:" >&2
      echo "  docker pull $IMAGE" >&2
      exit 1
    }

    for shard in \
      "Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf" \
      "Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf"; do
      [ -f "$MODEL_DIR/$shard" ] || {
        echo "ERROR: missing model shard: $MODEL_DIR/$shard" >&2
        exit 1
      }
    done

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

    "$DOCKER" run -d \
      --name "$CONTAINER" \
      --device nvidia.com/gpu=all \
      -p "0.0.0.0:$PORT:8080" \
      --ulimit memlock=-1:-1 \
      --shm-size 2g \
      --stop-timeout 120 \
      -v "$DATA_DIR:/data" \
      -v "$MODEL_DIR:/models:ro" \
      -v "$KEY_FILE:/run/secrets/strata-api-key:ro" \
      -e FAMILY=qwen \
      -e MODEL=IQ3_XXS \
      -e MODEL_PATH=/models \
      -e VISION=off \
      -e DRAFTING=off \
      -e CONTEXT=128k \
      -e API_KEY_FILE=/run/secrets/strata-api-key \
      -e PORT=8080 \
      "$IMAGE" >/dev/null
    echo "Started $CONTAINER on port $PORT."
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
