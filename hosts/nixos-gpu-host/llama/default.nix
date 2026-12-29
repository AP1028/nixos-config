# llama.cpp runtime for GGUF models on nixos-gpu-host.
#
# Uses the pinned upstream llama.cpp CUDA 12.8 build under ~/.model/tools and
# splits layers across all four RTX 2080 Ti cards.  llama.cpp has no tensor
# parallel mode; layer split is the equivalent four-GPU deployment route.
{
  config,
  pkgs,
  ...
}: let
  user = config.local.username;
  home = "/home/${user}";
  runtimeDir = "/var/lib/llama-cpp";

  runLlamaServer = pkgs.writeShellScriptBin "run-llama-server" ''
    set -euo pipefail
    export PATH="/run/wrappers/bin:/run/current-system/sw/bin:$PATH"
    BIN="${home}/.model/tools/llama.cpp/bin/llama-server.wrapper"
    RUNTIME_DIR="''${LLAMA_RUNTIME_DIR:-${runtimeDir}}"
    PID_FILE="$RUNTIME_DIR/llama-server.pid"
    LOG_FILE="$RUNTIME_DIR/llama.log"
    MODEL="''${LLAMA_MODEL:?LLAMA_MODEL is required}"
    ALIAS="''${LLAMA_ALIAS:-$(basename "$MODEL")}"
    PORT="''${PORT:-9002}"
    CTX="''${LLAMA_CTX:?LLAMA_CTX is required}"
    THREADS="''${LLAMA_THREADS:-8}"
    [ -x "$BIN" ] || { echo "ERROR: missing llama.cpp runtime: $BIN" >&2; exit 1; }
    [ -f "$MODEL" ] || { echo "ERROR: missing GGUF model: $MODEL" >&2; exit 1; }
    mkdir -p "$RUNTIME_DIR"
    if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
      echo "ERROR: llama-server is already running (pid $(cat "$PID_FILE")); stop it with stop-llama-server." >&2
      exit 1
    fi
    rm -f "$PID_FILE"
    args=(
      -m "$MODEL"
      --host 127.0.0.1
      --port "$PORT"
      --alias "$ALIAS"
      --no-webui
      --parallel 1
      -ngl 99
      -sm layer
      -ts 1,1,1,1
      -c "$CTX"
      -t "$THREADS"
    )
    if [ -n "''${LLAMA_CTK:-}" ]; then args+=(-ctk "$LLAMA_CTK"); fi
    if [ -n "''${LLAMA_CTV:-}" ]; then args+=(-ctv "$LLAMA_CTV"); fi
    if [ -n "''${LLAMA_EXTRA_ARGS:-}" ]; then
      read -r -a extra <<< "''${LLAMA_EXTRA_ARGS}"
      args+=("''${extra[@]}")
    fi
    cd "$RUNTIME_DIR"
    setsid nohup "$BIN" "''${args[@]}" > "$LOG_FILE" 2>&1 < /dev/null &
    echo $! > "$PID_FILE"
    echo "Started llama-server: model=$MODEL alias=$ALIAS port=$PORT ctx=$CTX"
    echo "Log: $LOG_FILE"
  '';

  stopLlamaServer = pkgs.writeShellScriptBin "stop-llama-server" ''
    set -euo pipefail
    export PATH="/run/current-system/sw/bin:$PATH"
    RUNTIME_DIR="''${LLAMA_RUNTIME_DIR:-${runtimeDir}}"
    PID_FILE="$RUNTIME_DIR/llama-server.pid"
    if [ ! -f "$PID_FILE" ]; then
      echo "No llama-server pid file at $PID_FILE."
      exit 0
    fi
    PID=$(cat "$PID_FILE")
    if kill -0 "$PID" 2>/dev/null; then
      kill -TERM "$PID" 2>/dev/null || true
      for _ in $(seq 1 40); do
        kill -0 "$PID" 2>/dev/null || break
        sleep 0.5
      done
      kill -KILL "$PID" 2>/dev/null || true
    fi
    rm -f "$PID_FILE"
    echo "Stopped llama-server (pid $PID)."
  '';
in {
  systemd.tmpfiles.rules = [
    "d ${runtimeDir} 0755 ${user} users -"
  ];
  environment.systemPackages = [
    runLlamaServer
    stopLlamaServer
  ];
}
