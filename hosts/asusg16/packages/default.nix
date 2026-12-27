# Clash Verge Rev was dropped from nixpkgs as unmaintained; it now comes from
# the community flake input asusg16-clash-verge (see
# modules/services/clash-verge.nix). `nixos-update-flake` bumps it with the host.
{
  pkgs,
  lib,
  inputs,
  ...
}: let
  docSkillsNode = pkgs.callPackage ../../../packages/document-skills-node {};
  dsh = pkgs.callPackage ../../../packages/deepseek-harness {
    deepseek-harness-master =
      inputs.nixpkgs-master.legacyPackages.${pkgs.stdenv.hostPlatform.system}.deepseek-harness;
    deepseek-harness-src = inputs.deepseek-harness-src;
  };
  # `dsh-tui` is the same CLI on the dedicated dsh-tui profile; the
  # @deepseek-harness-tui/dsh-tui bundle layer installed there supplies the
  # terminal front door. A standalone wrapper package, not a bin/ file baked
  # into the harness build, so changing the alias never recompiles dsh.
  dshTui = pkgs.writeShellScriptBin "dsh-tui" ''
    exec ${dsh}/bin/dsh --profile dsh-tui "$@"
  '';
  # PyMuPDF needs MuPDF built with enableCxx, whose wrapper generator assumes
  # libclang's Type.get_declaration() resolves forward declarations to the
  # struct definition. Current libclang returns the forward declaration;
  # recover the definition explicitly.
  mupdfWithClangFix = pkgs.mupdf.overrideAttrs (old: {
    patches =
      (old.patches or [])
      ++ [
        ../../../packages/mupdf-libclang-definition.patch
      ];
  });
  # python3.14's tables package runs its full 6851-test suite in installCheck,
  # which currently fails with 44 failures against the nixpkgs numpy/blosc2
  # versions. The tests are not part of the runtime contract we need here.
  python3ForDocs = pkgs.python3.override {
    packageOverrides = self: super: {
      tables = super.tables.overrideAttrs (old: {
        doCheck = false;
        doInstallCheck = false;
      });
    };
  };
in {
  imports = [
    ../../../modules/packages/common

    ./craftapps.nix

    ../../../modules/packages/graalvm.nix
    ../../../modules/packages/wechat.nix
    ../../../modules/packages/steam.nix
    ../../../modules/packages/flatpak-bottles.nix
    ../../../modules/packages/flatpak-baidunetdisk.nix
    ../../../modules/packages/flatpak-flatseal.nix
    ../../../modules/packages/flatpak-netease.nix
    ../../../modules/packages/r2modman.nix
    ../../../modules/packages/davinci.nix
    ../../../modules/packages/opencode.nix
    ../../../modules/packages/codex.nix
    ../../../modules/packages/wpsoffice.nix
    ../../../modules/packages/controller-rebind.nix
    ../../../modules/packages/apfs.nix
    ../../../modules/packages/sakura.nix
  ];

  environment.systemPackages = with pkgs; [
    (pkgs.callPackage ../../../packages/ysm-java {})
    dsh
    dshTui
    # Kimi Code CLI (MoonshotAI/kimi-code), via its upstream flake.
    inputs.kimi-code.packages.${pkgs.stdenv.hostPlatform.system}.kimi-code
    # Google Antigravity CLI (`agy`), from official nixpkgs.
    antigravity-cli
    # Amulet pins numpy~=1.17 and unstable dropped numpy 1.x: keep the whole
    # Amulet Python stack on the stable track instead of mixing nixpkgs.
    ((import inputs.nixpkgs-stable {
        system = pkgs.stdenv.hostPlatform.system;
        config.allowUnfree = true;
      })
      .callPackage
      ../../../packages/amulet-map-editor {})
    (pkgs.callPackage ../../../packages/virtuoso-cli {})
    # The Reims vGPU QEMU fork and its macOS guest were dropped (see
    # docs/archive/reims-vgpu.md); packages/reims-vgpu is left in the tree unreferenced
    # rather than wired into any host.
    llvm
    spirv-tools
    brightnessctl
    dialog
    iproute2
    libnotify
    netcat-openbsd
    # Hugging Face Hub CLI (`hf`) for downloading models/datasets.
    huggingface-cli

    brave
    firefox
    mpv
    vlc
    ffmpeg
    kdePackages.okular
    marktext
    rayburst
    qbittorrent
    qalculate-qt
    pinta
    peazip
    audacity
    easyeffects
    (whisper-cpp.override {cudaSupport = true;}) # local speech-to-text, CUDA-accelerated for lecture transcription
    poppler-utils

    discord
    feishu
    zoom-us

    (hmcl.overrideAttrs (old: {
      runtimeDeps = old.runtimeDeps ++ [pkgs.stdenv.cc.cc.lib];
    }))
    owmods-cli
    owmods-gui
    steam-run
    umu-launcher
    appimage-run
    gamescope
    (prismlauncher.override {
      jdks = with pkgs; [
        temurin-bin-8
        temurin-bin-17
        temurin-bin-21
        temurin-bin-25
        graalvm-ce_21
        graalvmPackages.graalvm-oracle_17
        graalvmPackages.graalvm-oracle_25
      ];
    })

    # Xwayland with the composite restore blit NOPed - workaround for the
    # Cadence-close DE freeze (docs/cadence-freeze.md). hiPrio shadows the real
    # xwayland's bin/Xwayland in /run/current-system/sw/bin, which is the
    # path kwin launches.
    (lib.hiPrio (pkgs.callPackage ../../../packages/patched-xwayland.nix {
      # Follow the rolling nixpkgs xwayland. The nixpkgs-cadence pin was only
      # needed while the damage-walk patch was active; that patch is now
      # commented out because xwayland 24.1.15 has the upstream root-cause fix.
      # xwayland =
      #   inputs.nixpkgs-cadence.legacyPackages.${pkgs.stdenv.hostPlatform.system}.xwayland;
    }))

    freecad
    blender

    alejandra
    shellcheck
    clang
    gcc
    gdb
    gnumake
    valgrind
    neovim
    nixd
    tmux
    universal-ctags
    vscode

    graalvmPackages.graalvm-oracle_25
    graalvmPackages.graalvm-oracle_17
    graalvm-ce_21
    temurin-bin-8
    temurin-bin-17
    (lib.hiPrio temurin-bin-21)
    temurin-bin-25

    pkgsCross.riscv32-embedded.buildPackages.gcc
    spike
    dtc
    yosys
    # verilator 5.052's SystemC smoke test fails against this nixpkgs'
    # systemc 3.0.2 (C++ ABI mismatch, undefined sc_api_version C++20
    # symbols); commented out until upstream fixes it.
    # verilator

    # Python deps for the ZCode document skills (pdf/docx/pptx/xlsx):
    # reportlab/pypdf/pymupdf/pikepdf/pdfplumber = pdf core, python-docx/
    # python-pptx/defusedxml = office editing, openpyxl/xlsxwriter/pandas =
    # spreadsheets, matplotlib = charts, markitdown = text extraction,
    # pyhanko = pdf signatures, pypdfium2 = pdf rendering, playwright = HTML→PDF
    # The wrapper inherits Python's passthru.doc; NixOS installs it through
    # extraOutputsToInstall, but Sphinx 9.2 cannot build Python 3.14's docs here.
    (builtins.removeAttrs (python3ForDocs.withPackages (ps:
      with ps; [
        dbus-python
        pdftotext
        pygobject3
        tkinter
        reportlab
        pypdf
        (ps.pymupdf.override {mupdf = mupdfWithClangFix;})
        pikepdf
        pdfplumber
        defusedxml
        python-docx
        python-pptx
        openpyxl
        xlsxwriter
        pandas
        matplotlib
        markitdown
        pyhanko
        pypdfium2
        playwright
      ])) ["doc"])

    # Node modules for the document skills (docx-js/pptxgenjs/playwright/pdf-lib/
    # sharp) - see packages/document-skills-node; NODE_PATH/PLAYWRIGHT_BROWSERS_PATH
    # below wire them into node and playwright.
    nodejs
    docSkillsNode
    # dsh-superagent prerequisites: pnpm builds/installs the bundle (`dsh plugin`
    # forwards to pnpm in the profile directory) and gh >= 2.48 is the GitHub CLI
    # the agent's `gh-agent` wrapper drives. See packages/dsh-superagent and
    # modules/home/dsh.nix for the bundled profile.
    pnpm
    gh
    # pdf skill extras: ghostscript (compress), ocrmypdf (OCR), diff-pdf
    # (compare), tectonic (LaTeX route; downloads its package cache on first run)
    ghostscript
    ocrmypdf
    diff-pdf
    tectonic

    gimp3-with-plugins
    go-musicfox
    krita
    obs-studio
    obs-studio-plugins.obs-vkcapture
    bili-live-tool
    bilibili
    bilibili-tui
    biliup-rs

    aircrack-ng
    freerdp
    iw
    openconnect
    openvpn
    usbutils
    wirelesstools
    zenmap

    parsec-bin
    moonlight-qt

    distrobox
    nvitop

    texliveFull
    dotnet-sdk_9

    quota
    smartmontools
    e2fsprogs
    ntfsprogs

    acpica-tools
    powertop
    linuxPackages_latest.turbostat

    libreoffice-qt-stable

    wireshark
    wireshark-cli

    speedtest
    speedtest-cli

    tigervnc
    tcsh
    ksh
  ];

  environment.sessionVariables = {
    # document-skills-node: bare `require('docx')` etc. resolves from here
    NODE_PATH = "${docSkillsNode}/lib/node_modules";
    PLAYWRIGHT_BROWSERS_PATH = "${docSkillsNode}/share/playwright-browsers";
  };

  programs.java = {
    enable = true;
    package = pkgs.zulu21;
  };

  programs.nomm = {
    enable = true;
    # Upstream's Gradle toolchain asks for vendor JetBrains, but this nixpkgs'
    # JetBrains JDK reports java.vendor=NixOS, so the build cannot find the
    # toolchain. Reuse the already-installed 5.6.0 build for now.
    package = pkgs.symlinkJoin {
      name = "nomm-5.6.0-pinned";
      paths = [
        (builtins.storePath "/nix/store/f8g8zjh5s8c9lc4h2n4arid1c06ky1p8-nomm-5.6.0")
      ];
    };
  };

  programs.nix-ld.enable = true;
  programs.nix-ld.libraries = with pkgs; [stdenv.cc.cc.lib];

  # AI desktop pet: overlay window pinned over the desktop, screen awareness,
  # plugins. Needs an OpenAI-compatible endpoint + a character pack, both
  # configured in the app (data lives in ~/.local/share/Sakura).
  programs.sakura.enable = true;
  # SakuraTTS CPU runtime for the pet's voice output. The GPT-SoVITS plugin connects to
  # it as an existing HTTP service (upstream publishes no Linux bundle, and the plugin's
  # own installer needs conda). Set `programs.sakura.sakuratts.modelDirectory` to a
  # prepared CPU model directory to have the systemd user service start automatically.
  programs.sakura.sakuratts.enable = true;
  # Official GPT-SoVITS API server on the RTX (CUDA). Both voice backends are manual
  # systemd user services on port 9880; starting one stops the other:
  #   systemctl --user start sakuratts     # CPU SakuraTTS
  #   systemctl --user start gpt-sovits    # GPU GPT-SoVITS
  # gpt-sovits needs a one-time runtime install first: gpt-sovits-install
  programs.sakura.gpt-sovits.enable = true;
}
