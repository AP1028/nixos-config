# nvdriver's kernel modules for one kernel, everything kernel-open/Kbuild builds: nvidia_rs.ko
# (RM API, built-in UVM), nvidia_rs_modeset.ko, nvidia_rs_drm.ko (only when the kernel has
# CONFIG_DRM) and nvidia_rs_peermem.ko (GPUDirect RDMA).
{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
  python3,
  binutils-unwrapped,
  kmod,
  rustToolchain,
  src,
  version,
  revision,
}: let
  kdir = "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build";

  makeFlags =
    kernelModuleMakeFlags
    ++ [
      "KERNEL_UNAME=${kernel.modDirVersion}"
      "KERNEL_SOURCES=${kernel.dev}/lib/modules/${kernel.modDirVersion}/source"
      "KERNEL_OUTPUT=${kdir}"
      "RUSTC=${rustToolchain}/bin/rustc"
    ];
  make = "make -j\"$NIX_BUILD_CORES\" ${lib.escapeShellArgs makeFlags}";
in
  stdenv.mkDerivation {
    pname = "nvdriver";
    version = "${version}-${kernel.version}";
    inherit src;

    nativeBuildInputs =
      kernel.moduleBuildDependencies
      ++ [
        rustToolchain
        python3
        kmod # modinfo for tools/check_kernel_module.py
      ];

    # tools/check_kernel_module.py reads the kernel config from here, and parses GNU objdump syntax
    KERNEL_OUTPUT = kdir;
    preBuild = ''
      mkdir -p reports
      export PATH=${binutils-unwrapped}/bin:$PATH
    '';

    # The Rust object is partially linked with `ld -r --gc-sections` (src/nvidia/Makefile), which
    # upstream runs with GNU ld even on clang kernels; the kernel flags would hand it ld.lld. The
    # top-level `make modules` would link it again with them, so its other two steps run here.
    buildPhase = ''
      runHook preBuild
      ${make} -C src/nvidia all LD=${binutils-unwrapped}/bin/ld OBJCOPY=${binutils-unwrapped}/bin/objcopy
      llvm=
      ! grep -qx CONFIG_CC_IS_CLANG=y ${kdir}/.config || llvm=LLVM=1
      ${make} -C ${kdir} $llvm M="$PWD/kernel-open" modules
      python3 tools/check_kernel_module.py
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      ${make} -C ${kdir} M="$PWD/kernel-open" \
        INSTALL_MOD_PATH="$out" INSTALL_MOD_DIR=extra/nvdriver modules_install
      runHook postInstall
    '';

    passthru = {inherit kernel rustToolchain revision;};

    meta = {
      description = "nvdriver kernel modules (nvidia_rs, nvidia_rs_modeset, nvidia_rs_drm, nvidia_rs_peermem) for Linux ${kernel.version}";
      homepage = "https://github.com/QuixiAI/nvdriver";
      license = lib.licenses.mit;
      platforms = ["x86_64-linux"];
    };
  }
