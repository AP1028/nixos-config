# DeepSeek Harness (dsh) with Desktop GUI support.
#
# Nixpkgs packages the CLI and web UI only (pkgs/by-name/de/deepseek-harness).
# This file builds on that derivation and adds the Electron desktop client
# (dsh-desktop) from the same source tree:
#
#  - native/system prebuilds: static Landlock launcher and glibc/musl
#    system.node (flock) built against the Nixpkgs Node headers;
#  - sharp rebuilt from source against Nix libvips: its prebuilt Node binding
#    embeds its own GLib, which interposes with the GLib Electron links and
#    segfaults image work in the desktop host;
#  - desktop primary runtime: official Node.js, CPython and the locked wheels
#    from scripts/primary-runtime/lock.json, all fetched ahead of time so the
#    sandbox needs no network;
#  - NixOS-compatible bundled interpreters (patchelf'd Node/Python);
#  - desktop-runtime.json, an Electron 44 wrapper and a desktop entry.
#
# Nixpkgs' expose-internals patch lets the CLI, the web UI and Electron's Node
# resolve internal modules, so dsh itself no longer needs an official Node
# runtime.
#
# Version selection picks the newest of the nixpkgs input (nixos-unstable),
# the nixpkgs-master input, and the official upstream source flake input
# (deepseek-harness-src, bumped by `nixos-update-flake` for this host). Nixpkgs candidates
# use their nixpkgs source/pnpm hashes; a newer upstream source reuses the
# winning nixpkgs packaging with upstream's source and the matching pnpm hash
# from `upstreamPnpmHashes`.
#
# Hosts whose nixpkgs predates this package (the stable VM fleet) should pass
# the whole nixpkgs-unstable package set at the call site:
#   inputs.nixpkgs.legacyPackages.${system}.callPackage ./deepseek-harness {}
{
  lib,
  stdenv,
  bashInteractive,
  binutils,
  electron_44,
  fetchPnpmDeps,
  fetchurl,
  glib,
  glibc,
  makeWrapper,
  node-gyp,
  nodejs_24,
  patchelf,
  pkg-config,
  pkgsStatic,
  pnpm_11,
  python3,
  vips,
  zlib,
  deepseek-harness,
  deepseek-harness-master ? deepseek-harness,
  deepseek-harness-src ? null,
}: let
  # Choose the newest of three candidates:
  #   1. nixpkgs unstable (`deepseek-harness`, from the flake's nixpkgs input)
  #   2. nixpkgs master (`deepseek-harness-master`, from nixpkgs-master)
  #   3. upstream source (`deepseek-harness-src`, a non-flake flake input
  #      pointing at github:deepseek-ai/deepseek-harness; nixos-update-flake
  #      bumps it together with this host's other inputs).
  # The nixpkgs candidates keep their own nixpkgs source + pnpm hashes.  Only
  # when the upstream source is strictly newer do we reuse the newer nixpkgs
  # derivation's packaging with upstream's source/version and its pnpm hash.
  nixpkgsPackage =
    if lib.versionOlder deepseek-harness.version deepseek-harness-master.version
    then deepseek-harness-master
    else deepseek-harness;

  upstreamVersion =
    if deepseek-harness-src == null
    then null
    else (builtins.fromJSON (builtins.readFile "${deepseek-harness-src}/package.json")).version;

  # pnpm dependency hashes keyed by upstream package.json version.  Add the
  # new hash here when bumping to an upstream version whose pnpm-lock.yaml
  # differs; nixpkgs selections use nixpkgs' own hash instead.
  upstreamPnpmHashes = {
    "0.3.0-rc.2" = "sha256-h0Ipp85XrMOEnlwlKv5cbPQlGf2p3ynqgkB4MpwZio0=";
    "0.4.0-alpha.2" = "sha256-NsJdcUyez25Xjg4t12noUw13K8PWqdZptPJ71rhzSWk=";
    "0.4.0-rc.1" = "sha256-NsJdcUyez25Xjg4t12noUw13K8PWqdZptPJ71rhzSWk=";
  };

  # Source revision for the client build stamp (upstream source has no .git).
  upstreamRev =
    if deepseek-harness-src == null
    then null
    else deepseek-harness-src.rev or "unknown";

  useUpstream =
    upstreamVersion
    != null
    && lib.versionOlder nixpkgsPackage.version upstreamVersion;

  selectedPackage =
    if !useUpstream
    then nixpkgsPackage
    else
      nixpkgsPackage.overrideAttrs (old: {
        version = upstreamVersion;
        src = deepseek-harness-src;
        pnpmDeps = fetchPnpmDeps {
          pname = old.pname or "deepseek-harness";
          version = upstreamVersion;
          src = deepseek-harness-src;
          pnpm = pnpm_11;
          fetcherVersion = 4;
          hash =
            upstreamPnpmHashes.${upstreamVersion}
            or (throw "deepseek-harness: add a pnpmDeps hash for upstream ${upstreamVersion} to packages/deepseek-harness/default.nix");
        };
        preBuild = ''
          export DSH_CLIENT_COMMIT_HASH=${upstreamRev}
          export DSH_CLIENT_BUILD_PROFILE="official";
        '';
      });
in
  selectedPackage.overrideAttrs (old: let
    runtimeTarget =
      if stdenv.hostPlatform.isAarch64
      then "linux-arm64"
      else "linux-x64";
    runtimeArch =
      if stdenv.hostPlatform.isAarch64
      then "arm64"
      else "x64";
    tsrsPlatform = "${runtimeTarget}-gnu";

    lock = builtins.fromJSON (builtins.readFile "${old.src}/scripts/primary-runtime/lock.json");
    primaryLock = lock.targets.${runtimeTarget};
    primaryPythonArchive = "cpython-${lock.pythonVersion}+${lock.pythonRelease}-${primaryLock.pythonTarget}-install_only_stripped.tar.gz";

    primaryNodeAsset = fetchurl {
      url = "https://nodejs.org/dist/v${lock.nodeVersion}/node-v${lock.nodeVersion}-${primaryLock.nodeArchive}";
      sha256 = primaryLock.nodeSha256;
    };
    primaryPythonAsset = fetchurl {
      url = "https://github.com/astral-sh/python-build-standalone/releases/download/${lock.pythonRelease}/${primaryPythonArchive}";
      sha256 = primaryLock.pythonSha256;
    };
    primaryWheelAssets = map (wheel: {
      inherit (wheel) sha256;
      asset = fetchurl {
        inherit (wheel) url sha256;
      };
    }) (primaryLock.wheels ++ lock.wheels);

    runtimeLibPath = lib.makeLibraryPath [glibc stdenv.cc.cc.lib zlib];

    # Read the desktop host protocol generation from the selected source tree
    # (4 for 0.2.x, 5 for 0.3.0-rc.2).
    hostProtocolLine =
      lib.findFirst (line: lib.hasPrefix "export const DESKTOP_HOST_PROTOCOL_VERSION" line) null
      (lib.splitString "\n" (builtins.readFile "${old.src}/apps/desktop/src/host-protocol.ts"));
    desktopProtocolVersion =
      if hostProtocolLine == null
      then throw "deepseek-harness: cannot find DESKTOP_HOST_PROTOCOL_VERSION in apps/desktop/src/host-protocol.ts"
      else lib.toInt (builtins.head (builtins.match ".*= ([0-9]+) as const.*" hostProtocolLine));
  in {
    nativeBuildInputs = (old.nativeBuildInputs or []) ++ [makeWrapper patchelf binutils node-gyp pkg-config python3];

    # Rebuilt sharp links Nix libvips; libvips' own GLib must be the one Electron
    # loads, and the wrapper's library path is not enough for the CLI.
    buildInputs = (old.buildInputs or []) ++ [vips glib];

    preBuild =
      (old.preBuild or "")
      + ''
        # tsrs ships its compiler as an ELF expecting the conventional Linux
        # dynamic loader. NixOS has no /lib64/ld-linux-x86-64.so.2 (x86_64) or
        # /lib/ld-linux-aarch64.so.1 (aarch64), so execve fails with ENOENT.
        # Patch the host-platform binary before the source build uses it.
        tsrsBins="$(find node_modules/.pnpm -type f -path '*/node_modules/@tsrs/${tsrsPlatform}/tsrs')"
        if [ -z "$tsrsBins" ]; then
          echo "deepseek-harness: tsrs native binary not found" >&2
          exit 1
        fi
        while IFS= read -r tsrsBin; do
          chmod u+w "$tsrsBin"
          patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} \
            --set-rpath ${lib.makeLibraryPath [glibc stdenv.cc.cc.lib zlib]} "$tsrsBin"
        done <<< "$tsrsBins"
      '';

    postPatch =
      (old.postPatch or "")
      + ''
        # Nixpkgs' static musl compiler replaces upstream's expected musl-gcc.
        substituteInPlace native/system/scripts/build.ts \
          --replace-fail \
            "'musl-gcc'" \
            "'${lib.getExe pkgsStatic.stdenv.cc}'"

        # NixOS does not provide /bin/bash; default terminal-bash to a store path.
        substituteInPlace packages/terminal/terminal-bash/src/config.ts \
          --replace-fail \
            "export const DEFAULT_BASH_SHELL = '/bin/bash'" \
            "export const DEFAULT_BASH_SHELL = '${lib.getExe bashInteractive}'"

        # Keep CSS virtual module ids relative so built client bundles do not embed
        # the Nix build root (/build/source/...) in their generated comments.
        substituteInPlace packages/client/tsdown.client.ts \
          --replace-fail \
            "return CSS_VIRTUAL_PREFIX + abs + CSS_VIRTUAL_SUFFIX" \
            "return CSS_VIRTUAL_PREFIX + relative(process.cwd(), abs) + CSS_VIRTUAL_SUFFIX" \
          --replace-fail \
            "return INLINE_CSS_VIRTUAL_PREFIX + abs + CSS_VIRTUAL_SUFFIX" \
            "return INLINE_CSS_VIRTUAL_PREFIX + relative(process.cwd(), abs) + CSS_VIRTUAL_SUFFIX" \
          --replace-fail \
            "return GLOBAL_CSS_VIRTUAL_PREFIX + abs + CSS_VIRTUAL_SUFFIX" \
            "return GLOBAL_CSS_VIRTUAL_PREFIX + relative(process.cwd(), abs) + CSS_VIRTUAL_SUFFIX" \
          --replace-fail \
            "const fileId = virtualId.slice(CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length)" \
            "const fileId = resolvePath(virtualId.slice(CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length))" \
          --replace-fail \
            "const fileId = virtualId.slice(INLINE_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length)" \
            "const fileId = resolvePath(virtualId.slice(INLINE_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length))" \
          --replace-fail \
            "const fileId = virtualId.slice(GLOBAL_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length)" \
            "const fileId = resolvePath(virtualId.slice(GLOBAL_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length))"

        # The DevTools frontend build has the same problem: its CSS virtual ids
        # embed the absolute build path in rolldown's region comments. Keep them
        # relative to the frontend root and resolve them again on load.
        substituteInPlace packages/experimental/inspector/scripts/devtools/vite.ts \
          --replace-fail \
            'return `''${VIRTUAL}css:''${file.slice(0, -3)}.mjs`' \
            'return `''${VIRTUAL}css:''${sourcePath.slice(0, -3)}.mjs`' \
          --replace-fail \
            'const path = id.slice(`''${VIRTUAL}css:`.length, -4)' \
            'const path = join(front, id.slice(`''${VIRTUAL}css:`.length, -4))'

        # The primary-runtime staging directory contains the extracted Python
        # distribution's read-only directories, which Node's recursive rmSync
        # cannot unlink; GNU rm chmods them before removing.
        substituteInPlace scripts/primary-runtime/prepare.ts \
          --replace-fail \
            "rmSync(staging, { recursive: true, force: true })" \
            "execFileSync('rm', ['-rf', staging])"
      '';

    postBuild =
      (old.postBuild or "")
      + ''
        # Native system payload: static Landlock launcher plus glibc/musl flock
        # addons for @deepseek-ai/node-addon-system.
        pnpm --dir native/system run build:native

        # Assemble the Desktop primary runtime (official Node/Python + locked
        # wheels) from pre-fetched assets: preparePrimaryRuntime reads the download
        # cache by sha256, so the sandbox needs no network.
        primaryCache="$NIX_BUILD_TOP/dsh-primary-cache"
        primaryOut="$NIX_BUILD_TOP/dsh-primary-out"
        mkdir -p "$primaryCache" "$primaryOut"
        cp ${primaryNodeAsset} "$primaryCache/${primaryLock.nodeSha256}"
        cp ${primaryPythonAsset} "$primaryCache/${primaryLock.pythonSha256}"
        ${lib.concatMapStrings (wheel: ''
            cp ${wheel.asset} "$primaryCache/${wheel.sha256}"
          '')
          primaryWheelAssets}
        chmod u+w "$primaryCache"/*

        cat > prepare-primary-runtime.mjs <<'EOF'
        import { preparePrimaryRuntime } from './scripts/primary-runtime/prepare.ts'

        await preparePrimaryRuntime({
          target: process.argv[5],
          output: process.argv[2],
          cache: process.argv[3],
          version: process.argv[4],
        })
        EOF
        ${lib.getExe nodejs_24} --import tsx/esm prepare-primary-runtime.mjs "$primaryOut" "$primaryCache" ${old.version} ${runtimeTarget}
        rm -f prepare-primary-runtime.mjs prepare-primary-runtime.mjs.tsbuildinfo
      '';

    postInstall = ''
      desktop="$out/libexec/dsh-desktop"
      mkdir -p "$desktop"
      cp -r "$NIX_BUILD_TOP/dsh-primary-out/primary-runtime" "$desktop/primary-runtime"
      chmod -R u+w "$desktop"

      # Upstream's Node/Python payloads expect a system loader; patch them for
      # the Nix store. Python's `python`/`python3` are relative symlinks to the
      # versioned binary, so only patch the regular file.
      patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} \
        --set-rpath ${runtimeLibPath} \
        "$desktop/primary-runtime/dependencies/node/bin/node"
      for pythonBin in "$desktop"/primary-runtime/dependencies/python/bin/python3.*; do
        case "$pythonBin" in
          *-config) continue ;;
        esac
        if [ -f "$pythonBin" ] && [ ! -L "$pythonBin" ]; then
          patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} \
            --add-rpath ${runtimeLibPath} \
            "$pythonBin"
        fi
      done

      # Runtime descriptor validated by the desktop project manager. The shell
      # runs unpackaged here, so the recorded Node version is informational.
      DESKTOP_VERSION=${old.version} \
      BUNDLED_NODE_VERSION=${lock.nodeVersion} \
      ${lib.getExe nodejs_24} - "$out" <<'NODE'
      const { readFileSync, writeFileSync } = require('node:fs')
      const out = process.argv[2]
      const version = process.env.DESKTOP_VERSION
      const pnpmVersion = JSON.parse(
        readFileSync(out + '/libexec/dsh/apps/desktop/node_modules/pnpm/package.json', 'utf8')).version
      const release = {
        schemaVersion: 1,
        version,
        hostProtocolVersion: ${toString desktopProtocolVersion},
        nodeVersion: process.env.BUNDLED_NODE_VERSION,
        pnpmVersion,
      }
      const sharedPackages = ['@deepseek-ai/dsh', '@deepseek-ai/dsh-desktop-host'].map((name) => ({
        name,
        version,
        path: 'node_modules/' + name,
      }))
      writeFileSync(out + '/libexec/dsh/desktop-runtime.json',
        JSON.stringify({ schemaVersion: 1, release, platform: 'linux', arch: '${runtimeArch}', sharedPackages, files: [] }, null, 2) + '\n')
      NODE

      makeWrapper ${lib.getExe' electron_44 "electron"} $out/bin/dsh-desktop \
        --add-flags "$out/libexec/dsh/apps/desktop" \
        --set DSH_DESKTOP_DSH_DIR "$out/libexec/dsh" \
        --set DSH_DESKTOP_PRIMARY_RUNTIME_DIR "$desktop/primary-runtime" \
        --prefix LD_LIBRARY_PATH : ${runtimeLibPath}

      install -Dm644 "$out/libexec/dsh/apps/desktop/resources/icon.png" \
        "$out/share/icons/hicolor/512x512/apps/dsh-desktop.png"
      mkdir -p "$out/share/applications"
      cat > "$out/share/applications/dsh-desktop.desktop" <<'EOF'
      [Desktop Entry]
      Type=Application
      Name=DeepSeek Harness
      Comment=DeepSeek Harness AI agent desktop client
      Exec=dsh-desktop %U
      Icon=dsh-desktop
      Terminal=false
      Categories=Development;Utility;
      Keywords=DeepSeek;Harness;AI;Agent;
      EOF

      # sharp: rebuild its native addon for Electron instead of shipping the
      # prebuilt Node binding.
      #
      # The prebuilt addon links a libvips that statically embeds its own GLib.
      # Electron already links Nix GLib/GObject, so the two GObject type systems
      # interpose: image work in the desktop host (a metadata/raw decode such as
      # attachment normalization) unrefs a GObject through the wrong type system
      # and the host dies with SIGSEGV. Rebuilding the addon from source against
      # Nix libvips, which links the same GLib Electron does, keeps one type
      # system. The loader prefers sharp/src/build/Release over @img.
      sharpPackage="$(find "$out/libexec/dsh/node_modules/.pnpm" -path '*/node_modules/sharp/package.json' -print -quit)"
      nodeAddonApi="$(dirname "$(find "$out/libexec/dsh/node_modules/.pnpm" -path '*/node_modules/node-addon-api/package.json' -print -quit)")"
      if [ -z "$sharpPackage" ] || [ "$nodeAddonApi" = "." ]; then
        echo "deepseek-harness: sharp or node-addon-api is missing from the pnpm store" >&2
        exit 1
      fi
      sharpDir="$(dirname "$sharpPackage")"
      # pnpm keeps sharp's dependencies (semver, detect-libc, @img) as siblings in
      # its virtual store, so copy that directory and build inside it.
      sharpStore="$(dirname "$sharpDir")"
      sharpVersion="$(${lib.getExe nodejs_24} -p "require('$sharpDir/package.json').version")"
      sharpBuild="$NIX_BUILD_TOP/sharp-build"
      rm -rf "$sharpBuild"
      mkdir -p "$sharpBuild"
      cp -rL "$sharpStore" "$sharpBuild/node_modules"
      chmod -R u+w "$sharpBuild"
      ln -sfn "$nodeAddonApi" "$sharpBuild/node_modules/node-addon-api"
      (
        cd "$sharpBuild/node_modules/sharp"
        PATH="${lib.getBin nodejs_24}/bin:$PATH" \
          SHARP_FORCE_GLOBAL_LIBVIPS=1 \
          npm_config_nodedir=${electron_44.headers} \
          PKG_CONFIG_PATH="${lib.getDev vips}/lib/pkgconfig:${lib.getDev glib}/lib/pkgconfig''${PKG_CONFIG_PATH:+:''${PKG_CONFIG_PATH}}" \
          node-gyp rebuild --directory=src --jobs="$NIX_BUILD_CORES"
      )
      install -Dm755 "$sharpBuild/node_modules/sharp/src/build/Release/sharp-${runtimeTarget}-$sharpVersion.node" \
        "$sharpDir/src/build/Release/sharp-${runtimeTarget}-$sharpVersion.node"
      patchelf --set-rpath "${
        lib.makeLibraryPath [vips glib glibc stdenv.cc.cc.lib zlib]
      }" "$sharpDir/src/build/Release/sharp-${runtimeTarget}-$sharpVersion.node"

      # Second desktop entry: the same shell, running the dsh-superagent profile
      # declared by modules/home/dsh.nix. The shell hardcodes
      # DSH_HOME/profiles/desktop for the profile and its lock; honour a profile
      # name from the environment so one shell can serve either profile.
      substituteInPlace "$out/libexec/dsh/apps/desktop/lib/main.js" \
        --replace-fail \
          'join(dshHome, "profiles", "desktop")' \
          'join(dshHome, "profiles", process.env.DSH_DESKTOP_PROFILE ?? "desktop")'

      # The two windows must be able to exist at once, so this entry gets its own
      # Electron user-data directory (the single-instance lock is per user-data),
      # and it retires a legacy tmux superagent service before starting, because
      # the state directory admits one orchestrator.
      cat > "$out/bin/dsh-superagent-desktop" <<EOF
      #!${stdenv.shell}
      if command -v tmux >/dev/null 2>&1 && tmux has-session -t dsh-superagent 2>/dev/null; then
        tmux kill-session -t dsh-superagent || true
        sleep 3
      fi
      export DSH_DESKTOP_PROFILE=superagent
      exec "$out/bin/dsh-desktop" --user-data-dir="\$HOME/.config/@deepseek-ai/dsh-desktop-superagent" "\$@"
      EOF
      chmod 755 "$out/bin/dsh-superagent-desktop"

      cat > "$out/share/applications/dsh-superagent-desktop.desktop" <<EOF
      [Desktop Entry]
      Type=Application
      Name=DeepSeek Superagent
      Comment=DeepSeek Harness desktop client on the dsh-superagent profile
      Exec=dsh-superagent-desktop %U
      Icon=dsh-desktop
      Terminal=false
      Categories=Development;Utility;
      Keywords=DeepSeek;Harness;Superagent;AI;Agent;
      EOF
    '';

    installCheckPhase =
      old.installCheckPhase
      + ''
        app="$out/libexec/dsh"
        desktop="$out/libexec/dsh-desktop/primary-runtime"

        test -x "$out/bin/dsh-desktop"
        test -x "$out/bin/dsh-superagent-desktop"
        test -f "$out/share/applications/dsh-superagent-desktop.desktop"
        grep -Fq 'process.env.DSH_DESKTOP_PROFILE ?? "desktop"' "$app/apps/desktop/lib/main.js"
        test -f "$app/desktop-runtime.json"
        test -f "$desktop/runtime.json"

        "$desktop/dependencies/node/bin/node" -e 'process.exit(0)'
        LD_LIBRARY_PATH=${runtimeLibPath} \
          "$desktop/dependencies/python/bin/python3" -I -B -c \
            'import numpy, pandas, docx, pptx, openpyxl, lxml, PIL'
        "$desktop/dependencies/node/bin/node" "$desktop/dependencies/pnpm/bin/pnpm.mjs" --version

        native="$app/native/system/packages/${runtimeTarget}/bin"
        test -x "$native/landlock-run"
        "$native/landlock-run" --probe | grep -Eq '^landlock: (fully|partially) enforced$'
        test -f "$native/glibc/system.node"
        test -f "$native/musl/system.node"
      '';

    # The bundled Node/Python binaries are patched by hand in postInstall; the
    # default strip/patchELF pass corrupts the official Node binary.
    dontPatchELF = true;
    dontStrip = true;
    dontPatchShebangs = true;
  })
# ---------------------------------------------------------------------------
# Old source-based implementation (kept for reference; superseded by the
# nixpkgs-based derivation above). Do not edit.
# ---------------------------------------------------------------------------
# # DeepSeek Harness (dsh) — built from the upstream monorepo at dsh-v0.2.1-rc.2
# # (commit 687f282e8625c6b8d11ff58211a90524be2e4317).
# #
# # Uses the upstream pnpm-lock.yaml via fetchPnpmDeps and builds the TS/web
# # workspace with pnpmBuildHook. The whole tree is shipped because dsh resolves
# # workspace packages in-tree at runtime (linkWorkspacePackages), so the loader's
# # bare imports of workspace specifiers need the mirrored root node_modules.
# #
# # Compared with the open nixpkgs PRs:
# # - #552467: source-based build, Nix bash default, native landlock-run compiler
# #   substitution, pnpm/Node runtime handling.
# # - #553134: npm-artifact packaging; this config replaces that with upstream
# #   source now that a matching public tag exists.
# # - #554081: simplified pnpm build + web boot test; we keep its install layout
# #   and add back native landlock, Nix bash, official Node runtime, and richer
# #   install checks.
# #
# # The Electron desktop client is packaged from the same tree: upstream has no
# # Linux release, so the shell runs unpackaged ("development" mode) against the
# # built workspace, with a desktop-runtime.json descriptor and a "primary
# # runtime" payload (pinned Node, Python, and Office wheels) assembled from
# # scripts/primary-runtime/lock.json. `dsh-desktop` wraps the Nixpkgs Electron.
# #
# # Update notes: bump `version`, `rev`/`hash`, and the `fetchPnpmDeps` hash. The
# # source tarball has no .git, so also update `DSH_CLIENT_COMMIT_HASH` in
# # `preBuild` to the new pinned commit. Bump `nodeRuntimeVersion` (and its hash)
# # when upstream moves to a Node release the current runtime cannot run. The
# # primary-runtime assets are read from the pinned source's lock.json, so no
# # hashes change there; bump `desktopProtocolVersion` when upstream's
# # apps/desktop/src/host-protocol.ts does.
#
# {
#   lib,
#   stdenv,
#   bashInteractive,
#   electron_44,
#   fetchFromGitHub,
#   fetchPnpmDeps,
#   fetchurl,
#   glibc,
#   makeBinaryWrapper,
#   makeWrapper,
#   nodejs_24,
#   nodejs-slim_24,
#   patchelf,
#   pkgsStatic,
#   pnpm_11,
#   pnpmBuildHook,
#   pnpmConfigHook,
#   versionCheckHook,
#   zlib,
# }:
#
# let
#   # dsh's profile resolution loads internal Node modules through
#   # node-addon-require-builtin, whose native addon pattern-matches the getter
#   # code inside the running Node executable. The Nixpkgs-built Node is not
#   # recognized (GCC emits an extra `xor edi,edi` before the getter's `ret`),
#   # so the runtime is the official upstream build, patched to run on NixOS.
#   # The Nixpkgs Node still drives the pnpm build.
#   nodeRuntimeVersion = "24.19.0";
#
#   # Upstream ships linux-x64 and linux-arm64 assets for everything natively:
#   # the official Node builds, the primary-runtime lock.json targets, and the
#   # native/system prebuild manifests. Select the host's target so aarch64
#   # builds need no emulation.
#   runtimeTarget = if stdenv.hostPlatform.isAarch64 then "linux-arm64" else "linux-x64";
#   # Node's process.arch value for runtimeTarget, recorded in desktop-runtime.json.
#   runtimeArch = if stdenv.hostPlatform.isAarch64 then "arm64" else "x64";
#
#   runtimeNode = stdenv.mkDerivation {
#     pname = "dsh-runtime-node";
#     version = nodeRuntimeVersion;
#
#     src = fetchurl {
#       url = "https://nodejs.org/dist/v${nodeRuntimeVersion}/node-v${nodeRuntimeVersion}-${runtimeTarget}.tar.xz";
#       hash =
#         if stdenv.hostPlatform.isAarch64 then
#           "sha256-AUQ8Hhop5THMrVpG/vpt9JDSGJxJ95VZBK7Nuw/ob9w="
#         else
#           "sha256-FLNC5xIE+BG95hU76OBLYq72PCNv75K1X5yDFUtAlkc=";
#     };
#
#     nativeBuildInputs = [ patchelf ];
#
#     dontConfigure = true;
#     dontBuild = true;
#     dontStrip = true;
#     dontPatchELF = true;
#
#     installPhase = ''
#       runHook preInstall
#
#       mkdir -p $out/bin
#       cp bin/node $out/bin/node
#       patchelf \
#         --set-interpreter ${stdenv.cc.bintools.dynamicLinker} \
#         --set-rpath ${lib.makeLibraryPath [ glibc stdenv.cc.cc.lib ]} \
#         $out/bin/node
#
#       runHook postInstall
#     '';
#
#     meta = {
#       description = "Node.js runtime for dsh (official upstream build)";
#       homepage = "https://nodejs.org";
#       license = lib.licenses.mit;
#       mainProgram = "node";
#       platforms = [
#         "x86_64-linux"
#         "aarch64-linux"
#       ];
#       sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
#     };
#   };
#
#   runtimePnpm = pnpm_11.override { nodejs-slim = nodejs-slim_24; };
#
#   # Electron desktop release metadata (see apps/desktop/src/host-protocol.ts).
#   desktopProtocolVersion = 4;
# in
# stdenv.mkDerivation (finalAttrs: let
#   # Primary runtime inputs pinned by the same source tree. `builtins.readFile`
#   # on the fixed-output source path makes the lock available at evaluation
#   # time, so wheel and interpreter URLs never need to be copied here.
#   lock = builtins.fromJSON (builtins.readFile "${finalAttrs.src}/scripts/primary-runtime/lock.json");
#   primaryTarget = runtimeTarget;
#   primaryLock = lock.targets.${primaryTarget};
#   primaryPythonArchive = "cpython-${lock.pythonVersion}+${lock.pythonRelease}-${primaryLock.pythonTarget}-install_only_stripped.tar.gz";
#   primaryNodeAsset = fetchurl {
#     url = "https://nodejs.org/dist/v${lock.nodeVersion}/node-v${lock.nodeVersion}-${primaryLock.nodeArchive}";
#     sha256 = primaryLock.nodeSha256;
#   };
#   primaryPythonAsset = fetchurl {
#     url = "https://github.com/astral-sh/python-build-standalone/releases/download/${lock.pythonRelease}/${primaryPythonArchive}";
#     sha256 = primaryLock.pythonSha256;
#   };
#   primaryWheelAssets = map (wheel: {
#     inherit (wheel) sha256;
#     asset = fetchurl {
#       inherit (wheel) url sha256;
#     };
#   }) (primaryLock.wheels ++ lock.wheels);
# in
# {
#   pname = "deepseek-harness";
#   version = "0.2.1-rc.2";
#
#   src = fetchFromGitHub {
#     owner = "deepseek-ai";
#     repo = "deepseek-harness";
#     rev = "687f282e8625c6b8d11ff58211a90524be2e4317";
#     hash = "sha256-WcPs3q4NFTRnH2y1Rc/o7/rvJAOe8s7isoTQYf8APFU=";
#   };
#
#   # fetchPnpmDeps downloads the entire dependency tree (several GB of
#   # cross-platform binaries) in one shot and dies on the first network blip.
#   # The stock installPhase is therefore overridden to:
#   #  - keep the pnpm store in a persistent dir for the whole builder run, so
#   #    retried attempts resume already-downloaded packages instead of starting
#   #    over;
#   #  - configure pnpm itself with many more fetch retries and much longer
#   #    timeouts;
#   #  - retry the whole `pnpm install` up to 5 times before giving up.
#   #
#   # The pinned output hash is unaffected: the fixup phase normalizes the store
#   # (sorted json, fixed permissions, sorted tar, dumped sqlite), so the output
#   # is byte-identical however the downloads landed.
#   pnpmDeps = (fetchPnpmDeps {
#     inherit (finalAttrs) pname version src;
#     pnpm = pnpm_11;
#     fetcherVersion = 4;
#     hash = "sha256-C9Aw9AS4r7zubaEuT6mLXQ+AhhMVlTxPZRKTpzRUkcU=";
#   }).overrideAttrs (old: {
#     installPhase = ''
#       runHook preInstall
#
#       mkdir -p $out
#       storePath="$HOME/dsh-pnpm-store"
#
#       versionAtLeast () {
#         local cur_version=$1 min_version=$2
#         printf "%s\0%s" "$min_version" "$cur_version" | sort -zVC
#       }
#
#       lockfileVersion="$(yq -r .lockfileVersion pnpm-lock.yaml)"
#       if [[ ''${lockfileVersion:0:1} -gt ${lib.versions.major pnpm_11.version} ]]; then
#         echo "ERROR: lockfileVersion $lockfileVersion in pnpm-lock.yaml is too new for pnpm ${lib.versions.major pnpm_11.version}!"
#         exit 1
#       fi
#
#       pushd "$HOME"
#       pnpmVersion=$(pnpm --version)
#       if versionAtLeast "$pnpmVersion" "11"; then
#         export pnpm_config_pm_on_fail=ignore
#         export pnpm_config_side_effects_cache=false
#         export pnpm_config_update_notifier=false
#       fi
#       pnpm config set store-dir "$storePath"
#       # Tolerate a flaky network: retry individual package fetches up to 10
#       # times with backoff, and allow a single fetch up to 10 minutes.
#       pnpm config set fetch-retries 10
#       pnpm config set fetch-retry-mintimeout 5000
#       pnpm config set fetch-retry-maxtimeout 120000
#       pnpm config set fetch-timeout 600000
#       popd
#
#       for attempt in 1 2 3 4 5; do
#         echo "=== dsh pnpm fetch: attempt $attempt of 5 ==="
#         # Drop incomplete downloads left behind by a failed attempt.
#         rm -rf "$storePath"/{v3,v10,v11}/tmp
#         if pnpm install \
#             --force \
#             --ignore-scripts \
#             --registry="$NIX_NPM_REGISTRY" \
#             --frozen-lockfile; then
#           break
#         fi
#         if [ "$attempt" -ge 5 ]; then
#           echo "pnpm install failed after 5 attempts" >&2
#           exit 1
#         fi
#         echo "pnpm install failed on attempt $attempt; retrying in 30s" >&2
#         sleep 30
#       done
#
#       echo 4 > $out/.fetcher-version
#
#       runHook postInstall
#     '';
#   });
#
#   nativeBuildInputs = [
#     makeBinaryWrapper
#     makeWrapper
#     nodejs_24
#     patchelf
#     pnpm_11
#     pnpmConfigHook
#     pnpmBuildHook
#   ];
#
#   postPatch = ''
#     # Nixpkgs' static musl compiler replaces upstream's expected musl-gcc.
#     substituteInPlace native/system/scripts/build.ts \
#       --replace-fail \
#         "'musl-gcc'" \
#         "'${lib.getExe pkgsStatic.stdenv.cc}'"
#
#     # NixOS does not provide /bin/bash; default terminal-bash to a store path.
#     substituteInPlace packages/terminal/terminal-bash/src/config.ts \
#       --replace-fail \
#         "export const DEFAULT_BASH_SHELL = '/bin/bash'" \
#         "export const DEFAULT_BASH_SHELL = '${lib.getExe bashInteractive}'"
#
#     # Keep CSS virtual module ids relative so built client bundles do not embed
#     # the Nix build root (/build/source/...) in their generated comments.
#     substituteInPlace packages/client/tsdown.client.ts \
#       --replace-fail \
#         "return CSS_VIRTUAL_PREFIX + abs + CSS_VIRTUAL_SUFFIX" \
#         "return CSS_VIRTUAL_PREFIX + relative(process.cwd(), abs) + CSS_VIRTUAL_SUFFIX" \
#       --replace-fail \
#         "return INLINE_CSS_VIRTUAL_PREFIX + abs + CSS_VIRTUAL_SUFFIX" \
#         "return INLINE_CSS_VIRTUAL_PREFIX + relative(process.cwd(), abs) + CSS_VIRTUAL_SUFFIX" \
#       --replace-fail \
#         "return GLOBAL_CSS_VIRTUAL_PREFIX + abs + CSS_VIRTUAL_SUFFIX" \
#         "return GLOBAL_CSS_VIRTUAL_PREFIX + relative(process.cwd(), abs) + CSS_VIRTUAL_SUFFIX" \
#       --replace-fail \
#         "const fileId = virtualId.slice(CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length)" \
#         "const fileId = resolvePath(virtualId.slice(CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length))" \
#       --replace-fail \
#         "const fileId = virtualId.slice(INLINE_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length)" \
#         "const fileId = resolvePath(virtualId.slice(INLINE_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length))" \
#       --replace-fail \
#         "const fileId = virtualId.slice(GLOBAL_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length)" \
#         "const fileId = resolvePath(virtualId.slice(GLOBAL_CSS_VIRTUAL_PREFIX.length, -CSS_VIRTUAL_SUFFIX.length))"
#
#     # The DevTools frontend build (new in 0.2.1) has the same problem: its CSS
#     # virtual ids embed the absolute build path in rolldown's region comments.
#     # Keep them relative to the frontend root and resolve them again on load.
#     substituteInPlace packages/experimental/inspector/scripts/devtools/vite.ts \
#       --replace-fail \
#         'return `''${VIRTUAL}css:''${file.slice(0, -3)}.mjs`' \
#         'return `''${VIRTUAL}css:''${sourcePath.slice(0, -3)}.mjs`' \
#       --replace-fail \
#         'const path = id.slice(`''${VIRTUAL}css:`.length, -4)' \
#         'const path = join(front, id.slice(`''${VIRTUAL}css:`.length, -4))'
#
#     # The primary-runtime staging directory contains the extracted Python
#     # distribution's read-only directories, which Node's recursive rmSync
#     # cannot unlink; GNU rm chmods them before removing.
#     substituteInPlace scripts/primary-runtime/prepare.ts \
#       --replace-fail \
#         "rmSync(staging, { recursive: true, force: true })" \
#         "execFileSync('rm', ['-rf', staging])"
#
#     # Run the Desktop Host under the official Node runtime: its runtime-probing
#     # addon (node-addon-require-builtin) does not recognize Electron's Node.
#     substituteInPlace apps/desktop/src/main.ts \
#       --replace-fail \
#         "  const node = process.execPath" \
#         "  const node = process.env.DSH_DESKTOP_NODE_EXECUTABLE ?? process.execPath"
#   '';
#
#   dontPatchShebangs = true;
#
#   # The bundled Node and Python runtimes are patched by hand in installPhase;
#   # the default strip/patchELF fixup pass corrupts the official Node binary.
#   dontPatchELF = true;
#   dontStrip = true;
#
#   preBuild = ''
#     # Source tarballs do not include .git; supply the pinned commit hash that
#     # scripts/client-build-environment.ts embeds into client artifacts.
#     export DSH_CLIENT_COMMIT_HASH=687f282
#   '';
#
#   postBuild = ''
#     pnpm --dir native/system run build:native
#
#     # Assemble the desktop primary runtime (upstream Node, Python, and Office
#     # wheels) without network: the pinned fetchurl assets are pre-seeded into
#     # the download cache the preparation script reads by sha256.
#     primaryCache="$NIX_BUILD_TOP/dsh-primary-cache"
#     primaryOut="$NIX_BUILD_TOP/dsh-primary-out"
#     mkdir -p "$primaryCache" "$primaryOut"
#     cp ${primaryNodeAsset} "$primaryCache/${primaryLock.nodeSha256}"
#     cp ${primaryPythonAsset} "$primaryCache/${primaryLock.pythonSha256}"
#     ${lib.concatMapStrings (wheel: ''
#       cp ${wheel.asset} "$primaryCache/${wheel.sha256}"
#     '') primaryWheelAssets}
#     chmod u+w "$primaryCache"/*
#
#     cat > prepare-primary-runtime.mjs <<'EOF'
#     import { preparePrimaryRuntime } from './scripts/primary-runtime/prepare.ts'
#
#     await preparePrimaryRuntime({
#       target: process.argv[5],
#       output: process.argv[2],
#       cache: process.argv[3],
#       version: process.argv[4],
#     })
#     EOF
#     ${lib.getExe nodejs_24} --import tsx/esm prepare-primary-runtime.mjs "$primaryOut" "$primaryCache" ${finalAttrs.version} ${runtimeTarget}
#     rm -f prepare-primary-runtime.mjs prepare-primary-runtime.mjs.tsbuildinfo
#   '';
#
#   installPhase = ''
#     runHook preInstall
#
#     mkdir -p $out/libexec/dsh
#     cp -r . $out/libexec/dsh/
#
#     # Optional cross-platform binary packages leave dangling symlinks in
#     # node_modules/.pnpm; drop them so the fixup phase passes.
#     find $out/libexec/dsh/node_modules/.pnpm -type l ! -exec test -e {} \; -delete
#
#     # pnpm only links workspace packages into each dependent package's own
#     # node_modules, so the loader's bare `import(name)` cannot resolve workspace
#     # specifiers from its own directory. Mirror the virtual store's scoped
#     # packages into the root node_modules so bare specifiers resolve anywhere.
#     shopt -s nullglob
#     store_scopes=("$out/libexec/dsh/node_modules/.pnpm/node_modules/"@*/)
#     for scope in "''${store_scopes[@]}"; do
#       scope_name=$(basename "$scope")
#       mkdir -p "$out/libexec/dsh/node_modules/$scope_name"
#       for pkg in "$scope"*; do
#         ln -sfn "../.pnpm/node_modules/$scope_name/$(basename "$pkg")" \
#           "$out/libexec/dsh/node_modules/$scope_name/$(basename "$pkg")"
#       done
#     done
#
#     # Use the slimmer runtime Node and keep pnpm available for `dsh plugin`.
#     while IFS= read -r file; do
#       substituteInPlace "$file" \
#         --replace-warn ${lib.getExe nodejs_24} ${lib.getExe runtimeNode}
#     done < <(find "$out/libexec/dsh" -type f -exec grep -IlF ${lib.getExe nodejs_24} {} +)
#
#     makeBinaryWrapper ${lib.getExe runtimeNode} $out/bin/dsh \
#       --add-flags "--expose-internals" \
#       --add-flags "$out/libexec/dsh/apps/cli/lib/bin.js" \
#       --prefix PATH : ${lib.makeBinPath [ runtimeNode runtimePnpm ]}
#
#     # --- Electron desktop client -------------------------------------------
#
#     # The primary runtime lives beside its office-skills assets, and dsh's
#     # desktop-host resolves pnpm/node-addon assets from the workspace root.
#     mkdir -p $out/libexec/dsh-desktop
#     cp -r "$NIX_BUILD_TOP/dsh-primary-out/primary-runtime" $out/libexec/dsh-desktop/primary-runtime
#     cp -r "$NIX_BUILD_TOP/dsh-primary-out/office-skills" $out/libexec/dsh-desktop/office-skills
#
#     # Upstream's prebuilt Node/Python expect a system loader; patch them for
#     # the Nix store the same way runtimeNode is patched.
#     chmod -R u+w $out/libexec/dsh-desktop
#     runtimeLibPath="${lib.makeLibraryPath [ glibc stdenv.cc.cc.lib ]}"
#     patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} \
#       --set-rpath "$runtimeLibPath" \
#       $out/libexec/dsh-desktop/primary-runtime/dependencies/node/bin/node
#     # python and python3 are now relative symlinks to the versioned
#     # interpreter (upstream smoke checks rely on that), so patch only the
#     # regular versioned binary; patching a symlink would replace it.
#     for pythonBin in $out/libexec/dsh-desktop/primary-runtime/dependencies/python/bin/python3.*; do
#       case "$pythonBin" in
#         *-config) continue ;;
#       esac
#       if [ -f "$pythonBin" ] && [ ! -L "$pythonBin" ]; then
#         patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} \
#           --add-rpath "$runtimeLibPath" \
#           "$pythonBin"
#       fi
#     done
#
#     # Release metadata the shell validates before starting the host: only the
#     # two core packages are required at runtime, and the host runs under the
#     # bundled Node runtime, not Electron's.
#     LEAD_VERSION=${finalAttrs.version} \
#     BUNDLED_NODE_VERSION=${nodeRuntimeVersion} \
#     ${lib.getExe nodejs_24} - "$out" <<'NODE'
#     const { readFileSync, writeFileSync } = require('node:fs')
#     const out = process.argv[2]
#     const version = process.env.LEAD_VERSION
#     const pnpmVersion = JSON.parse(
#       readFileSync(out + '/libexec/dsh/apps/desktop/node_modules/pnpm/package.json', 'utf8')).version
#     const release = {
#       schemaVersion: 1,
#       version,
#       hostProtocolVersion: ${toString desktopProtocolVersion},
#       nodeVersion: process.env.BUNDLED_NODE_VERSION,
#       pnpmVersion,
#     }
#     const sharedPackages = ['@deepseek-ai/dsh', '@deepseek-ai/dsh-desktop-host'].map((name) => ({
#       name,
#       version,
#       path: 'node_modules/' + name,
#     }))
#     writeFileSync(out + '/libexec/dsh/desktop-runtime.json',
#       JSON.stringify({ schemaVersion: 1, release, platform: 'linux', arch: '${runtimeArch}', sharedPackages, files: [] }, null, 2) + '\n')
#     NODE
#
#     makeWrapper ${lib.getExe' electron_44 "electron"} $out/bin/dsh-desktop \
#       --add-flags "$out/libexec/dsh/apps/desktop" \
#       --set DSH_DESKTOP_DSH_DIR "$out/libexec/dsh" \
#       --set DSH_DESKTOP_PRIMARY_RUNTIME_DIR "$out/libexec/dsh-desktop/primary-runtime" \
#       --set DSH_DESKTOP_NODE_EXECUTABLE ${lib.getExe runtimeNode} \
#       --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ glibc stdenv.cc.cc.lib zlib ]}"
#
#     install -Dm644 $out/libexec/dsh/apps/desktop/resources/icon.png \
#       $out/share/icons/hicolor/512x512/apps/dsh-desktop.png
#     install -Dm644 $out/libexec/dsh/apps/desktop/resources/icon.png \
#       $out/share/icons/hicolor/256x256/apps/dsh-desktop.png
#     mkdir -p $out/share/applications
#     cat > $out/share/applications/dsh-desktop.desktop <<'EOF'
#     [Desktop Entry]
#     Type=Application
#     Name=DeepSeek Harness
#     Comment=DeepSeek Harness AI agent desktop client
#     Exec=dsh-desktop %U
#     Icon=dsh-desktop
#     Terminal=false
#     Categories=Development;Utility;
#     Keywords=DeepSeek;Harness;AI;Agent;
#     EOF
#
#     runHook postInstall
#   '';
#
#   doInstallCheck = true;
#   nativeInstallCheckInputs = [ versionCheckHook ];
#   versionCheckProgramArg = "--version";
#
#   postInstallCheck = ''
#     app="$out/libexec/dsh"
#
#     "$out/bin/dsh" --help > /dev/null
#     DSH_HOME="$(mktemp -d)" \
#       "$out/bin/dsh" --profile headless --dump-default-config > /dev/null
#     DSH_HOME="$(mktemp -d)" \
#       "$out/bin/dsh" plugin --profile install-check --version \
#       | grep -Fx ${lib.escapeShellArg runtimePnpm.version}
#
#     webLog="$(mktemp)"
#     DSH_HOME="$(mktemp -d)" \
#       "$out/bin/dsh" web --host 127.0.0.1 --port 0 --no-open > "$webLog" 2>&1 &
#     webPid=$!
#
#     cleanupWeb() {
#       kill "$webPid" 2> /dev/null || true
#       wait "$webPid" 2> /dev/null || true
#     }
#
#     trap cleanupWeb EXIT
#
#     for _ in {1..100}; do
#       if ! kill -0 "$webPid" 2> /dev/null; then
#         cat "$webLog" >&2
#         exit 1
#       fi
#       webUrl="$(sed -n 's/^dsh web: //p' "$webLog")"
#       if [ -n "$webUrl" ]; then
#         break
#       fi
#       sleep 0.1
#     done
#     test -n "''${webUrl:-}"
#     # The token URL answers with a 303 that mints the session cookie; the
#     # index itself is then served from the clean root URL.
#     WEB_URL="$webUrl" ${lib.getExe runtimeNode} <<'NODE'
#     const root = new URL(process.env.WEB_URL);
#     const landing = await fetch(root, { redirect: "manual" });
#     const cookie = landing.headers.getSetCookie()[0]?.split(";")[0];
#     if (landing.status !== 303 || cookie === undefined) process.exit(1);
#     const response = await fetch(new URL("/", root), { headers: { cookie } });
#     if (!response.ok || !(await response.text()).includes("<html")) process.exit(1);
#     NODE
#
#     cleanupWeb
#     trap - EXIT
#
#     ptyPkg="$(find "$app/node_modules/.pnpm" -path '*/node_modules/node-pty/package.json' -print -quit)"
#     koffiPkg="$(find "$app/node_modules/.pnpm" -path '*/node_modules/koffi/package.json' -print -quit)"
#     addonPkg="$(find "$app/node_modules/.pnpm" -path '*/node_modules/node-addon-require-builtin/package.json' -print -quit)"
#     sharpPkg="$(find "$app/node_modules/.pnpm" -path '*/node_modules/sharp/package.json' -print -quit)"
#     test -n "$ptyPkg" -a -n "$koffiPkg" -a -n "$addonPkg" -a -n "$sharpPkg"
#     PTY="$(dirname "$ptyPkg")" KOFFI="$(dirname "$koffiPkg")" \
#       ADDON="$(dirname "$addonPkg")" SHARP="$(dirname "$sharpPkg")" \
#       ${lib.getExe runtimeNode} <<'NODE'
#     const path = require("node:path");
#     const pty = require(process.env.PTY);
#     const koffi = require(process.env.KOFFI);
#     const addon = require(process.env.ADDON);
#     const sharp = require(process.env.SHARP);
#
#     const child = pty.spawn("${stdenv.shell}", ["-c", "printf pty-ok"], {
#       cols: 80,
#       rows: 24,
#     });
#     let output = "";
#     child.onData((data) => output += data);
#     child.onExit(({ exitCode }) => {
#       if (exitCode !== 0 || !output.includes("pty-ok")) process.exit(1);
#     });
#     NODE
#
#     landlock="$app/native/system/packages/${primaryTarget}/bin/landlock-run"
#     test -x "$landlock"
#     "$landlock" --probe | grep -Eq '^landlock: (fully|partially) enforced$'
#
#     flockGlibc="$app/native/system/packages/${primaryTarget}/bin/glibc/system.node"
#     flockMusl="$app/native/system/packages/${primaryTarget}/bin/musl/system.node"
#     test -f "$flockGlibc" -a -f "$flockMusl"
#     (cd "$app" && ${lib.getExe runtimeNode} --input-type=module <<'NODE'
#     import { closeSync, mkdtempSync, openSync } from "node:fs";
#     import { tmpdir } from "node:os";
#     import { join } from "node:path";
#     const { tryLockExclusive } = await import("@deepseek-ai/node-addon-system/flock");
#     const dir = mkdtempSync(join(tmpdir(), "dsh-flock-"));
#     const fd = openSync(join(dir, "lock"), "w");
#     await tryLockExclusive(fd);
#     closeSync(fd);
#     NODE
#     )
#
#     if find "$app" -type l ! -exec test -e {} \; -print -quit | grep -q .; then
#       find "$app" -type l ! -exec test -e {} \; -print >&2
#       exit 1
#     fi
#
#     if grep -RIlE --exclude-dir=node_modules '/build/(source|tmp\.|\.home)' "$app"; then
#       exit 1
#     fi
#
#     # --- Desktop client checks ---------------------------------------------
#
#     desktop="$out/libexec/dsh-desktop"
#     test -f "$app/desktop-runtime.json"
#     test -x "$out/bin/dsh-desktop"
#     test -f "$out/share/applications/dsh-desktop.desktop"
#     for skill in office office-docx office-export-pdf office-pptx office-recalculate office-render office-xlsx; do
#       test -f "$desktop/office-skills/$skill/SKILL.md"
#     done
#
#     # The patched bundled interpreters must run without nix-ld. The wheels need
#     # libstdc++ and zlib, which the runtime Node would normally provide through
#     # its DT_RPATH; a direct Python launch gets them from the library path.
#     bundledNode="$desktop/primary-runtime/dependencies/node/bin/node"
#     bundledPython="$desktop/primary-runtime/dependencies/python/bin/python3"
#     "$bundledNode" -e 'process.exit(globalThis.process.versions.node ? 0 : 1)'
#     LD_LIBRARY_PATH="${lib.makeLibraryPath [ glibc stdenv.cc.cc.lib zlib ]}" \
#       "$bundledPython" -I -B -c 'import numpy, pandas, docx, pptx, openpyxl, lxml, PIL'
#     "$bundledNode" "$desktop/primary-runtime/dependencies/pnpm/bin/pnpm.mjs" --version
#   '';
#
#   meta = {
#     description = "AI agent harness with a plugin-based architecture";
#     homepage = "https://github.com/deepseek-ai/deepseek-harness";
#     downloadPage = "https://www.npmjs.com/package/@deepseek-ai/dsh";
#     license = lib.licenses.mit;
#     mainProgram = "dsh";
#     platforms = [
#       "x86_64-linux"
#       "aarch64-linux"
#     ];
#     sourceProvenance = with lib.sourceTypes; [
#       fromSource
#       binaryNativeCode
#     ];
#   };
# })

