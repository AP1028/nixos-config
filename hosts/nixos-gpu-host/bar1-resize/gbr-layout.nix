{
  lib,
  stdenv,
  kernel,
}:
stdenv.mkDerivation {
  pname = "gbr_layout";
  version = "0.2";
  src = lib.cleanSource ./gbr_layout;
  nativeBuildInputs = kernel.moduleBuildDependencies;

  buildPhase = ''
    runHook preBuild
    make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build M=$PWD modules
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -D gbr_layout.ko $out/lib/modules/${kernel.modDirVersion}/extra/gbr_layout.ko
    runHook postInstall
  '';
}
