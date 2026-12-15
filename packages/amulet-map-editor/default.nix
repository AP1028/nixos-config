# Amulet pins numpy~=1.17 (PyMCTranslate/amulet-core metadata). nixpkgs
# unstable removed numpy 1.x, so this package must be instantiated with the
# nixpkgs-stable package set (see the host's packages/default.nix).
{
  lib,
  stdenv,
  fetchurl,
  fetchgit,
  wrapGAppsHook3,
  libGLU,
  zlib,
  cmake,
  ninja,
  python312,
  rocksdb,
  makeWrapper,
}: let
  py = python312.pkgs;
  np = py.numpy_1;

  amulet-faulthandler = py.buildPythonPackage rec {
    pname = "amulet-faulthandler";
    version = "1.0.7";
    pyproject = true;
    src = fetchgit {
      url = "https://github.com/Amulet-Team/Amulet-Fault-Handler";
      rev = "542b6a04bd240eb5c197fca710f5569b52d0c1d7";
      hash = "sha256-oVtcEONgCsPKq2elQAgjqMReZwenY/lt4Yf2m48kuPg=";
    };
    build-system = with py; [setuptools wheel versioneer pybind11];
    nativeBuildInputs = [cmake ninja];
    dontUseCmakeConfigure = true;
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown
    pythonImportsCheck = ["amulet_faulthandler"];
    meta = {
      description = "Python fault handler for Amulet applications";
      homepage = "https://github.com/Amulet-Team/Amulet-Fault-Handler";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };

  amulet-nbt = py.buildPythonPackage rec {
    pname = "amulet-nbt";
    version = "2.1.8";
    pyproject = true;
    src = fetchgit {
      url = "https://github.com/Amulet-Team/Amulet-NBT";
      rev = "faeb8f8b7d8cf32a01d5bf1284fe96fac858f06c";
      hash = "sha256-+6Ed3zgXl8Hav7NN+TLisFLuE9+Rr8HhgL3b+P3qMWM=";
    };
    build-system = with py; [setuptools wheel cython versioneer np];
    dependencies = with py; [mutf8];
    dontCheckRuntimeDeps = true;
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown
    pythonImportsCheck = ["amulet_nbt"];
    meta = {
      description = "Python library for reading and writing binary NBT and stringified NBT";
      homepage = "https://github.com/Amulet-Team/Amulet-NBT";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };

  amulet-leveldb = py.buildPythonPackage rec {
    pname = "amulet-leveldb";
    version = "1.0.7";
    pyproject = true;
    src = fetchgit {
      url = "https://github.com/Amulet-Team/Amulet-LevelDB";
      rev = "1efad7ba7c1cb17d24d8737047c0f61c544e37c4";
      hash = "sha256-c5MvT0QU9XZgo1sGLZA8l8mfhPoNhYelDk7IkBdZFzo=";
      fetchSubmodules = true;
      postFetch = ''
        rm -r $out/zlib
      '';
    };
    postPatch = ''
      substituteInPlace setup.py \
        --replace-fail "versioneer.get_version()" "'${version}'"
    '';
    build-system = with py; [setuptools wheel cython versioneer];
    buildInputs = [zlib];
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown
    pythonImportsCheck = ["leveldb"];
    meta = {
      description = "Cython wrapper for Mojang's custom LevelDB";
      homepage = "https://github.com/Amulet-Team/Amulet-LevelDB";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };

  amulet-pybind11-extensions = py.buildPythonPackage rec {
    pname = "amulet-pybind11-extensions";
    version = "1.2.0a2";
    format = "setuptools";
    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/e0/e5/b98691942aea88b8c22ecd8d916392ec65af43dbc81a4a23ab4d5eaab76f/amulet_pybind11_extensions-1.2.0a2.tar.gz";
      hash = "sha256-LQXwqdNq7u9fNhZhe7os8TgCh+rj1/AhNpcaq1dTciU=";
    };
    nativeBuildInputs = with py; [setuptools versioneer pybind11 cmake ninja];
    dontUseCmakeConfigure = true;
    pythonImportsCheck = ["amulet.pybind11_extensions"];
    meta = {
      description = "Amulet's pybind11 extensions CMake package";
      homepage = "https://github.com/Amulet-Team/Amulet-pybind11-extensions";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };

  amulet-rocksdb = py.buildPythonPackage rec {
    pname = "amulet-rocksdb";
    version = "1.0.5";
    format = "setuptools";
    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/69/15/5910d03d8c105ad8bedcba5856e1f0fadd18efafc1775fce0b299e90c372/amulet_rocksdb-1.0.5.tar.gz";
      hash = "sha256-hpaB5NGQfeC/4W3T7inx/sZQGr6GUnCRF/ocA8AYXu0=";
    };

    zstdZ = fetchurl {
      url = "https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz";
      hash = "sha256-6zPlH0mhXgI5UM14Jcp0pKK0Pbg1SCWsJPwbfuCeb6M=";
    };

    rocksdbZ = fetchgit {
      url = "https://github.com/Amulet-Team/rocksdb";
      rev = "4153aebf840920ce41dbc47896febbd3020b9d5f";
      hash = "sha256-ArQuY4s7tWXYufr1Q1zhu6pgHRu8m3a0hOobObL+oOw=";
    };

    postPatch = ''
      tar xzf ${zstdZ} -C /tmp
      substituteInPlace setup.py \
        --replace-fail '"-B",' '"-DFETCHCONTENT_SOURCE_DIR_ZSTD=/tmp/zstd-1.5.7", "-DFETCHCONTENT_SOURCE_DIR_ROCKSDB=${rocksdbZ}", "-B",'
    '';

    nativeBuildInputs = with py; [
      setuptools
      versioneer
      pybind11
      cmake
      ninja
      amulet-pybind11-extensions
    ];
    buildInputs = [rocksdb];
    dontUseCmakeConfigure = true;
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown
    pythonImportsCheck = ["rocksdb"];
    meta = {
      description = "Pybind11 wrapper for Facebook's RocksDB";
      homepage = "https://github.com/Amulet-Team/Amulet-RocksDB";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };

  pymctranslate = py.buildPythonPackage rec {
    pname = "pymctranslate";
    version = "1.2.46";
    pyproject = true;
    src = fetchgit {
      # versioneer's parentdir_prefix is "PyMCTranslate-"; the checkout dir
      # name must be PyMCTranslate-<version> or it yields an invalid version.
      name = "PyMCTranslate-${version}";
      url = "https://github.com/gentlegiantJGC/PyMCTranslate";
      rev = "4711f3de25a1df436345ecb206c85e658c2a8ecf";
      hash = "sha256-lASBQuwuy1fhLjL/OovaKr/3rYg84RHeMpC32boFJ6Y=";
    };
    build-system = with py; [setuptools wheel versioneer];
    dependencies = with py; [np amulet-nbt];
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown
    dontCheckRuntimeDeps = true; # amulet-nbt reports 0+unknown from versioneer
    pythonImportsCheck = ["PyMCTranslate"];
    meta = {
      description = "Minecraft data translation system";
      homepage = "https://github.com/gentlegiantJGC/PyMCTranslate";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };

  minecraft-resource-pack = py.buildPythonPackage rec {
    pname = "minecraft-resource-pack";
    version = "1.4.11";
    pyproject = true;
    src = fetchgit {
      url = "https://github.com/Amulet-Team/Minecraft-Model-Reader";
      rev = "45a3461916b3f54e7823b76afa6724b56075ce7e";
      hash = "sha256-rmvfanjt6Z4SBGnBH5Ldp1T8QJCfdqVZKxSeD8LFivA=";
    };
    build-system = with py; [setuptools wheel versioneer];
    dependencies = with py; [pillow np amulet-nbt platformdirs];
    pythonRelaxDeps = ["platformdirs"];
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown
    dontCheckRuntimeDeps = true; # deps report 0+unknown from versioneer
    pythonImportsCheck = ["minecraft_model_reader"];
    doCheck = false;
    meta = {
      description = "Load block models from Minecraft resource packs";
      homepage = "https://github.com/Amulet-Team/Minecraft-Model-Reader";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };

  amulet-core = py.buildPythonPackage rec {
    pname = "amulet-core";
    version = "1.9.43";
    pyproject = true;
    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/e7/2a/1d71910f341651793937c2bdf65c77c39643d9eccac6fe971a252914baf9/amulet_core-1.9.43.tar.gz";
      hash = "sha256-3Yq7SAfRZ00pV/NBfjGvGtWbjcwuFG7x606zscYXueM=";
    };
    build-system = with py; [setuptools wheel cython versioneer np];
    dependencies = with py; [
      amulet-nbt
      amulet-leveldb
      pymctranslate
      amulet-rocksdb
      lz4
      portalocker
      platformdirs
    ];
    pythonRelaxDeps = ["portalocker" "platformdirs"];
    dontCheckRuntimeDeps = true;
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown
    pythonImportsCheck = ["amulet"];
    meta = {
      description = "Python library for reading and writing Minecraft save formats";
      homepage = "https://github.com/Amulet-Team/Amulet-Core";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
    };
  };
in
  py.buildPythonApplication rec {
    pname = "amulet-map-editor";
    version = "0.10.60";
    pyproject = true;

    src = fetchgit {
      url = "https://github.com/Amulet-Team/Amulet-Map-Editor";
      rev = "436da0a0149332e9dbb772c8364d2c55dc9a2730";
      hash = "sha256-1aZM9yd2NOWNmwbCfuEXCDg4JkcumrF0NlhZSU+PfZ8=";
    };

    postPatch = ''
      substituteInPlace setup.cfg \
        --replace-fail "wayland-lock-pointer;platform_system=='Linux'" ""
      # Remove the 30-day nag licence dialog
      substituteInPlace amulet_map_editor/api/framework/app.py \
        --replace-fail "if licence_dialog_show_time < time.time() - 3600 * 24 * 30:" \
        "if False and licence_dialog_show_time < time.time() - 3600 * 24 * 30:"
    '';

    build-system = with py; [
      setuptools
      wheel
      cython
      versioneer
      np
    ];

    dependencies = with py; [
      pillow
      (wxpython.overridePythonAttrs (_: {
        propagatedBuildInputs = [
          np
          pillow
          six
        ];
      }))
      pyopengl
      pymctranslate
      minecraft-resource-pack
      amulet-core
      amulet-nbt
      amulet-faulthandler
      platformdirs
      packaging
    ];

    pythonRelaxDeps = ["platformdirs"];
    dontCheckRuntimeDeps = true; # deps report 0+unknown from versioneer

    nativeBuildInputs = with py; [
      wrapGAppsHook3
      libGLU
    ];
    dontWrapGApps = true;

    postFixup = ''
          buildPythonPath "$out $propagatedBuildInputs"
          rm -f "$out/bin/".* "$out/bin/"*
          cat > "$out/bin/amulet_map_editor" << WRAPPER
      #!${stdenv.shell}
      export PYTHONPATH="$program_PYTHONPATH"
      export PYTHONNOUSERSITE="true"
      exec "${py.python.interpreter}" -m amulet_map_editor "\$@"
      WRAPPER
          chmod +x "$out/bin/amulet_map_editor"
          ln -sf amulet_map_editor "$out/bin/amulet_map_editor_no_console"
          mkdir -p "$out/share/applications" "$out/share/icons/hicolor/scalable/apps"
          cp "${src}/resource/img/cover.jpg" "$out/share/icons/hicolor/scalable/apps/amulet_map_editor.jpg"
          cat > "$out/share/applications/amulet_map_editor.desktop" << DESKTOP
      [Desktop Entry]
      Type=Application
      Name=Amulet Map Editor
      Comment=Minecraft world editor and converter
      Exec=$out/bin/amulet_map_editor
      Icon=amulet_map_editor
      Categories=Game;Utility;
      Terminal=false
      StartupNotify=true
      DESKTOP
    '';

    pythonImportsCheck = ["amulet_map_editor"];
    dontCheckPythonMetadata = true; # versioneer needs .git (stripped by fetchgit) -> 0+unknown

    meta = {
      description = "Minecraft world editor and converter supporting all versions since Java 1.12 and Bedrock 1.7";
      homepage = "https://www.amuletmc.com";
      changelog = "https://github.com/Amulet-Team/Amulet-Map-Editor/releases/tag/${version}";
      license = lib.licenses.unfree;
      platforms = lib.platforms.linux;
      mainProgram = "amulet_map_editor";
    };
  }
