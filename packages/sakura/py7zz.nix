# py7zz — thin Python wrapper around the 7-Zip CLI, not packaged in Nixpkgs.
#
# Sakura's packaged runtime pins py7zz==1.4.0 (packaging/requirements-*.lock)
# and imports it from both the core runtime (stage_distribution.py CORE_IMPORTS)
# and the bundled sakuratts plugin, which uses it as the .7z backend when
# py7zr is unavailable. The wheel ships its own `7zz` binary (dynamic, built for
# generic glibc), so autoPatchelf rewrites its interpreter/RPATH for NixOS.
#
# Bump the wheel version, URL and hash together with the pinned version in
# upstream's packaging/requirements-linux-x64.lock.
{
  lib,
  fetchurl,
  autoPatchelfHook,
  stdenv,
  python,
}: let
  wheels = {
    x86_64-linux = {
      url = "https://files.pythonhosted.org/packages/da/b8/8288eb0c8e465a4cd717614bcd2a5b5872560724aad2a0724ede8596aaed/py7zz-1.4.0-py3-none-manylinux_2_17_x86_64.manylinux2014_x86_64.whl";
      hash = "sha256-MqHOnWsOuUTMnognNQyHoxsVq81d8UbF7dS+H7+/dVw=";
    };
    aarch64-linux = {
      url = "https://files.pythonhosted.org/packages/16/9c/3373eb9f7692bd94586ecdbb2b09ec58e822850bfb54ad1e4549787308f2/py7zz-1.4.0-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.whl";
      hash = "sha256-24H9b+7ZMLvNMvjYvf+Z1f0mrBteSE3GNABamyX7VAE=";
    };
  };
  wheel =
    wheels.${stdenv.hostPlatform.system}
      or (throw "py7zz: unsupported platform ${stdenv.hostPlatform.system}");
in
  python.pkgs.buildPythonPackage {
    pname = "py7zz";
    version = "1.4.0";
    format = "wheel";

    src = fetchurl {
      inherit (wheel) url hash;
    };

    nativeBuildInputs = [autoPatchelfHook];

    # 7zz links libstdc++/libgcc_s/libpthread; the interpreter comes from stdenv.
    buildInputs = [stdenv.cc.cc.lib];

    # Declared by the wheel's METADATA (the CLI/auto-download extras also show up
    # in upstream's requirements lock).
    dependencies = [
      python.pkgs.requests
      python.pkgs.rich
      python.pkgs.typer
    ];

    # The wheel stores the binary without its executable bit after unpacking.
    postInstall = ''
      chmod +x "$out/${python.sitePackages}/py7zz/bin/7zz"
    '';

    doCheck = false;
    pythonImportsCheck = ["py7zz"];

    meta = {
      description = "Python wrapper around the 7zz CLI with a bundled 7-Zip binary";
      homepage = "https://github.com/py7zz/py7zz";
      license = lib.licenses.mit;
      platforms = lib.attrNames wheels;
    };
  }
