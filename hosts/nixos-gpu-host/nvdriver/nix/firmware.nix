# The pre-GSP firmware packs install.sh extracts with tools/extract_gv100_firmware.py: the signed
# GV100, Maxwell and Pascal firmware stored in the 580.178.04 nv-kernel.o_binary, copied unchanged
# into lib/firmware/nvidia-rs/580.178.04/{gv100,gm20x,gp100,gp10x}.fw. nvidia_rs requests them by
# that path whatever the userspace (src/nvidia/kernel/firmware_pack.rs). The tool checks the
# object's digest, so a different installer fails the build instead of producing other bytes.
{
  stdenvNoCC,
  python3,
  zstd,
  # NVIDIA-Linux-x86_64-580.178.04.run
  installer,
  extractor,
}:
stdenvNoCC.mkDerivation {
  pname = "nvdriver-firmware";
  version = "580.178.04";
  src = installer;

  nativeBuildInputs = [python3 zstd];

  # only the one object; `sh $src -x` runs the installer's own zstd, which the sandbox cannot
  # execute (nixpkgs' nvidia-x11 builder.sh unpacks the same way when that fails)
  unpackPhase = ''
    runHook preUnpack
    skip=$(sed 's/^skip=//; t; d' "$src")
    mkdir installer
    tail -n +"$skip" "$src" | zstd -dc | tar -x -C installer kernel/nvidia/nv-kernel.o_binary
    runHook postUnpack
  '';

  buildPhase = ''
    runHook preBuild
    fw=$out/lib/firmware/nvidia-rs/580.178.04
    python3 -I ${extractor} --family all \
      --rm-object installer/kernel/nvidia/nv-kernel.o_binary \
      --out "$fw/gv100.fw" --manifest "$TMPDIR/manifest.json"
    runHook postBuild
  '';

  dontInstall = true;

  # installed as is, like install.sh and the stock driver's firmware output
  passthru.compressFirmware = false;
}
