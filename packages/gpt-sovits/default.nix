{
  lib,
  stdenv,
  fetchFromGitHub,
  python312,
  uv,
  git,
  unzip,
  curl,
  # torchcodec (used by torchaudio for decoding) supports FFmpeg 4-8; nixpkgs' default
  # ffmpeg is 9, so pin the 7 series for both the CLI and the shared libraries.
  ffmpeg_7,
  cacert,
  writeShellScriptBin,
}: let
  # Official GPT-SoVITS (upstream RVC-Boss). This is the supported GPU voice path on
  # Linux: the API server (`api_v2.py`) speaks the GPT-SoVITS v2 HTTP API that the pet's
  # `sakura.tts.gpt-sovits` plugin connects to.
  #
  # Upstream's Linux install path is a pip/uv environment (CUDA PyTorch wheels are ~4 GB)
  # plus a downloaded pretrained-model archive. Rather than freezing that into the Nix
  # store, this package ships the pinned source tree and two commands:
  #
  #   gpt-sovits-install   create/refresh the runtime under $XDG_DATA_HOME/gpt-sovits
  #   gpt-sovits-api       run the API server from that runtime
  #
  # The runtime lives in user state because it is large and separately updatable; the
  # NixOS module's systemd unit runs `gpt-sovits-api` and is started manually.
  version = "2-pro";
  rev = "04a44eb977586645f33594b72af13a035a2056c6";

  src = fetchFromGitHub {
    owner = "RVC-Boss";
    repo = "GPT-SoVITS";
    inherit rev;
    hash = "sha256-2Te9dwK+sOhpoYSy3ftAO8qwjtx2aGqNBet3DM1Qfl0=";
  };

  # `venv` from the stdlib cannot seed pip (nixpkgs builds Python with
  # --without-ensurepip); use virtualenv's bundled pip instead of
  # ps.pip, whose python312 closure currently hits nixpkgs' sphinxHook →
  # sphinx-9.2.0 (disabled for Python 3.12) evaluation failure.
  pythonEnv = python312.withPackages (ps: [
    ps.virtualenv
  ]);

  runtimePath = lib.makeBinPath [
    git
    unzip
    curl
    ffmpeg_7
    uv
    pythonEnv
  ];

  # PyTorch's cu128 wheels load libcuda/libcublas from the NVIDIA driver; the bundled
  # extension modules also need libstdc++.
  libraryPath = lib.makeLibraryPath [
    (lib.getLib stdenv.cc.cc)
    (lib.getLib ffmpeg_7)
  ];

  commonEnv = ''
    export GPT_SOVITS_HOME="''${GPT_SOVITS_HOME:-$HOME/.local/share/gpt-sovits}"
    # torchcodec loads NVIDIA NPP/CUDA libraries with dlopen, so the wheel-bundled
    # site-packages/nvidia/*/lib directories must be on the loader path.
    nvidia_libs=""
    for directory in "$GPT_SOVITS_HOME"/venv/lib/python*/site-packages/nvidia/*/lib; do
      if [ -d "$directory" ]; then
        nvidia_libs="$directory''${nvidia_libs:+:$nvidia_libs}"
      fi
    done
    export LD_LIBRARY_PATH="/run/opengl-driver/lib:${libraryPath}''${nvidia_libs:+:$nvidia_libs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export SSL_CERT_FILE="${cacert}/etc/ssl/certs/ca-bundle.crt"
    export PATH="${runtimePath}:$PATH"
  '';

  install = writeShellScriptBin "gpt-sovits-install" ''
    set -euo pipefail
    ${commonEnv}

    skip_deps=0
    skip_models=0
    for argument in "$@"; do
      case "$argument" in
        --skip-deps) skip_deps=1 ;;
        --skip-models) skip_models=1 ;;
        *) echo "unknown option: $argument" >&2; exit 2 ;;
      esac
    done

    echo "==> runtime directory: $GPT_SOVITS_HOME"
    mkdir -p "$GPT_SOVITS_HOME"

    if [ ! -f "$GPT_SOVITS_HOME/api_v2.py" ]; then
      echo "==> installing pinned GPT-SoVITS source (${rev})"
      cp -r ${src}/. "$GPT_SOVITS_HOME/"
    fi
    # The store copies are mode 0555/0444; unzipping weights and editing configs needs a
    # writable tree, so re-open permissions on every run (idempotent).
    chmod -R u+w "$GPT_SOVITS_HOME"

    if [ "$skip_deps" -eq 0 ]; then
      echo "==> creating Python environment (CUDA 12.8 PyTorch)"
      ${pythonEnv}/bin/virtualenv --python ${pythonEnv}/bin/python3.12 "$GPT_SOVITS_HOME/venv"
      uv pip install --python "$GPT_SOVITS_HOME/venv/bin/python" \
        torch torchaudio torchcodec nvidia-npp-cu12 --index-url https://download.pytorch.org/whl/cu128
      grep -vE '^(torch|torchaudio|torchcodec)$' "$GPT_SOVITS_HOME/requirements.txt" \
        | grep -v '^--no-binary' > "$GPT_SOVITS_HOME/requirements.install.txt"
      uv pip install --python "$GPT_SOVITS_HOME/venv/bin/python" \
        -r "$GPT_SOVITS_HOME/requirements.install.txt"
    fi

    if [ "$skip_models" -eq 0 ] && [ ! -d "$GPT_SOVITS_HOME/GPT_SoVITS/pretrained_models/sv" ]; then
      echo "==> downloading pretrained models (about 1.5 GB)"
      if [ ! -f "$GPT_SOVITS_HOME/pretrained_models.zip" ]; then
        curl -L --fail --retry 3 -o "$GPT_SOVITS_HOME/pretrained_models.zip" \
          "https://www.modelscope.cn/models/XXXXRT/GPT-SoVITS-Pretrained/resolve/master/pretrained_models.zip"
      fi
      unzip -q -o "$GPT_SOVITS_HOME/pretrained_models.zip" -d "$GPT_SOVITS_HOME/GPT_SoVITS"
      rm -f "$GPT_SOVITS_HOME/pretrained_models.zip"
    fi

    if [ ! -f "$GPT_SOVITS_HOME/GPT_SoVITS/configs/tts_infer.yaml" ] \
       && [ -f "$GPT_SOVITS_HOME/GPT_SoVITS/configs/tts_infer.example.yaml" ]; then
      cp "$GPT_SOVITS_HOME/GPT_SoVITS/configs/tts_infer.example.yaml" \
        "$GPT_SOVITS_HOME/GPT_SoVITS/configs/tts_infer.yaml"
    fi

    echo
    echo "GPT-SoVITS runtime ready in $GPT_SOVITS_HOME"
    echo "  1. edit $GPT_SOVITS_HOME/GPT_SoVITS/configs/tts_infer.yaml (weights, reference audio)"
    echo "  2. start: systemctl start gpt-sovits   (or: gpt-sovits-api -p 9880)"
    echo "  3. in Sakura: 插件 -> GPT-SoVITS -> 连接已有服务 -> http://127.0.0.1:9880"
  '';

  api = writeShellScriptBin "gpt-sovits-api" ''
    set -euo pipefail
    ${commonEnv}
    if [ ! -x "$GPT_SOVITS_HOME/venv/bin/python" ]; then
      echo "GPT-SoVITS runtime is missing: run gpt-sovits-install first." >&2
      exit 1
    fi
    cd "$GPT_SOVITS_HOME"
    exec "$GPT_SOVITS_HOME/venv/bin/python" "$GPT_SOVITS_HOME/api_v2.py" "$@"
  '';
in
  stdenv.mkDerivation {
    pname = "gpt-sovits";
    inherit version src;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall
      mkdir -p $out/bin $out/share/gpt-sovits
      cp -r ${src}/. $out/share/gpt-sovits/
      install -m755 ${install}/bin/gpt-sovits-install $out/bin/gpt-sovits-install
      install -m755 ${api}/bin/gpt-sovits-api $out/bin/gpt-sovits-api
      runHook postInstall
    '';

    meta = {
      description = "GPT-SoVITS v2 API server (CUDA) with a user-space runtime installer";
      homepage = "https://github.com/RVC-Boss/GPT-SoVITS";
      license = lib.licenses.mit;
      platforms = ["x86_64-linux"];
      mainProgram = "gpt-sovits-api";
    };
  }
