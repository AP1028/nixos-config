{
  lib,
  stdenv,
  fetchFromGitHub,
  uv,
  python312,
  cacert,
  ffmpeg,
  makeWrapper,
  autoPatchelfHook,
  zlib,
}: let
  # SakuraTTS is the pet-optimised GPT-SoVITS inference engine behind the
  # `sakura.tts.sakuratts` plugin. Upstream publishes prebuilt bundles for Windows x64
  # and Apple silicon only; Linux is officially supported through a source install
  # (docs/linux.md: `uv sync --locked --extra cpu --extra japanese-text --extra english
  # --extra server`, then `python -m sakuratts ...`). This package builds exactly that
  # environment, so the pet can talk to it as an ordinary GPT-SoVITS HTTP service.
  version = "0.1.0";
  rev = "1d7f17c067a59ef44b90157647efe8926957b0bd";

  src = fetchFromGitHub {
    owner = "Rvosy";
    repo = "SakuraTTS";
    inherit rev;
    hash = "sha256-9FgSOoJl4wUuF25wHZDZsRp73tXs16uRGUiADG3SFJA=";
  };

  # virtualenv brings its own bundled pip; ps.pip's python312 closure currently
  # fails nixpkgs evaluation via sphinxHook → sphinx-9.2.0 (disabled for 3.12).
  python = python312.withPackages (ps: [ps.virtualenv]);

  extras = [
    "cpu"
    "japanese-text"
    "english"
    "server"
  ];

  # `uv.lock` pins every dependency; export it to a plain requirements file that can be
  # downloaded and installed without uv's resolver.
  requirements = stdenv.mkDerivation {
    pname = "sakuratts-requirements";
    inherit version src;

    nativeBuildInputs = [
      uv
      python312
    ];

    buildPhase = ''
      runHook preBuild
      export HOME=$TMPDIR
      export UV_PYTHON=${python312}/bin/python3.12
      export UV_NO_MANAGED_PYTHON=1
      export UV_CACHE_DIR=$TMPDIR/uv-cache
      export UV_PYTHON_DOWNLOADS=never
      export UV_NO_PROGRESS=1
      uv export --locked --no-hashes --no-emit-project --format requirements-txt \
        --python ${python312}/bin/python3.12 \
        ${lib.concatMapStringsSep " " (extra: "--extra ${extra}") extras} > requirements.txt
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm644 requirements.txt $out/requirements.txt
      runHook postInstall
    '';
  };

  # All runtime dependencies resolve to immutable wheels, so the download is the only
  # step that needs network access. Keeping it in a fixed-output derivation makes the
  # install step itself offline and reproducible.
  wheelhouse = stdenv.mkDerivation {
    pname = "sakuratts-wheelhouse";
    inherit version;

    dontUnpack = true;

    nativeBuildInputs = [
      python
      cacert
    ];

    buildPhase = ''
      runHook preBuild
      export HOME=$TMPDIR
      ${python}/bin/virtualenv --python ${python312}/bin/python3.12 $TMPDIR/venv
      export SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt
      export PIP_CERT=${cacert}/etc/ssl/certs/ca-bundle.crt
      $TMPDIR/venv/bin/pip download --no-deps --dest downloaded \
        -r ${requirements}/requirements.txt
      # The project itself is built from source without build isolation.
      $TMPDIR/venv/bin/pip download --no-deps --dest downloaded setuptools wheel
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp downloaded/*.whl $out/
      runHook postInstall
    '';

    outputHashMode = "recursive";
    outputHash = "sha256-VPqnsIvoKPDD22q7iRmKS0YW2vFpZuHIUOGhW+8Y/g0=";
  };
in
  stdenv.mkDerivation {
    pname = "sakuratts";
    inherit version src;

    nativeBuildInputs = [
      makeWrapper
      # The PyPI wheels (onnxruntime, numpy, pyopenjtalk) expect a system libstdc++;
      # patch their rpaths so they resolve against the Nix store instead.
      autoPatchelfHook
    ];

    buildInputs = [
      stdenv.cc.cc.lib
      zlib
    ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall
      mkdir -p $out/libexec
      ${python}/bin/virtualenv --python ${python312}/bin/python3.12 $out/libexec/venv
      $out/libexec/venv/bin/pip install --no-index --find-links ${wheelhouse} \
        -r ${requirements}/requirements.txt
      # Building the project itself without build isolation needs its backend installed.
      $out/libexec/venv/bin/pip install --no-index --find-links ${wheelhouse} setuptools wheel
      $out/libexec/venv/bin/pip install --no-index --no-build-isolation \
        --find-links ${wheelhouse} .
      mkdir -p $out/bin
      makeWrapper $out/libexec/venv/bin/sakuratts $out/bin/sakuratts \
        --prefix PATH : ${lib.makeBinPath [ffmpeg]} \
        --set PYTHONNOUSERSITE 1
      runHook postInstall
    '';

    meta = {
      description = "SakuraTTS CPU inference runtime for Linux (GPT-SoVITS compatible)";
      homepage = "https://github.com/Rvosy/SakuraTTS";
      license = lib.licenses.mit;
      platforms = ["x86_64-linux"];
      mainProgram = "sakuratts";
    };
  }
