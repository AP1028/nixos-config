# NixOS Configuration

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

Unified NixOS flake for a small home lab: two personal laptops, a bare-metal
GPU host, and five service VMs. All machines are built from this repository and
share host-agnostic modules under `modules/`.

## Hosts

| Host | Platform | Role |
| --- | --- | --- |
| `asusg16` | x86_64, RTX 5080 Mobile | Daily-driver workstation; gaming, creative apps, iGPU SR-IOV, and the ASUS ROG hardware setup |
| `macbook` | aarch64, Apple Silicon (Aurora) | NixOS-on-Apple-Silicon laptop; Aurora kernel with per-process 4 KiB user pages (`user4k=on`), Waydroid, box64/game-env |
| `nixos-gpu-host` | x86_64, 2× RTX 2080 Ti | GPU compute host: Turing tensor unlock, Docker vLLM (Qwen4-35B-A3B) and Strata (Qwen3.8-Flash-Next NVFP4, 1M context), fronted by model-control |
| `nixos-service-vm` | x86_64 VM | Game servers (Factorio, JZMF, HelloNeo) |
| `nixos-git-vm` | x86_64 VM | Gitea |
| `nixos-webapp-vm` | x86_64 VM | Public-facing nginx reverse proxy with TLS |
| `nixos-essential-vm` | x86_64 VM | OpenVPN/WireGuard, noip-duc, fastapi-dls license server |
| `nixos-file-vm` | x86_64 VM | ZFS storage, Samba, FileBrowser |

The VM host hardware (Proxmox setup, bridges, storage) is outside this
repository.

## Repository layout

- `flake.nix` — pinned inputs, per-host input views, and `nixosConfigurations`.
- `hosts/<host>/` — host-specific configuration, hardware facts, and packages.
- `modules/` — reusable NixOS, Home Manager, desktop, service, and system code.
- `packages/` — local package derivations and patches.
- `scripts/` — repository checks and maintenance scripts; `scripts/attic/`
  holds retired experiments.
- `docs/` — runbooks and reports (see [docs/README.md](docs/README.md)).
- `vms/macos/` — experimental macOS VM notes under Apple Silicon.

## Quick start

The normal path is to build from the repository itself as root:

```bash
./rebuild.sh asusg16
./rebuild.sh nixos-gpu-host
```

`rebuild.sh` is host-agnostic. It accepts `--host=HOST` as well as the
positional form, and supports `--replace-hardware` and `--abort-hardware` for
first-time installs or hardware-configuration replacement. On a first run it:

1. Creates `local.nix` from `local.nix.template` if it does not exist.
2. Symlinks `/etc/nixos` to this checkout if it is not already a symlink to it.
3. Runs `scripts/check.sh`.
4. Runs `nixos-rebuild switch --impure --flake "$CONFIG_DIR#$HOST"`.

`local.nix` is deliberately untracked and contains the primary username,
display name, and checkout path:

```nix
{ username = "main-user"; description = "Main User"; configDir = "/home/main-user/nixos-config"; }
```

`--impure` is required because `local.nix` is read from the working tree at
evaluation time. Never commit `local.nix`.

### Local assets and prerequisites

- **MacBook firmware:** Aurora's hardware module reads the Mac's vendor
  firmware from the EFI system partition at boot, so evaluation/building
  `macbook` no longer depends on a local firmware copy. The old
  `hosts/macbook/firmware/` backup (~52 MB, untracked) is now unused and kept
  only for reference.
- **Optional local assets:** `git-excluded/fonts/ms-fonts.zip` (optional
  Microsoft fonts) and `git-excluded/certs/` (the homeserver public
  certificate) are read through `/etc/nixos` when present. The certificate
  module warns at evaluation time instead of failing if the cert is absent.
- **Tools:** each host includes `alejandra`, `shellcheck`, and the Nix
  tooling needed by the scripts. On a fresh machine, install them before
  running checks manually.

## Checks

Run the same checks locally before committing:

```bash
./scripts/check.sh
```

Without an argument the script evaluates the current host's configuration.
Pass a host name (e.g. `./scripts/check.sh nixos-webapp-vm`) to check a
different host, or `--all` to evaluate every configured host.

The script runs:

1. `alejandra --check` over the repository.
2. `bash -n` syntax checks for every shell script.
3. `shellcheck -S warning` for every shell script.
4. `nix eval` for the current or specified host, or
   `nix flake check --no-build --impure` for every configured host when
   `--all` is given.

`rebuild.sh` calls this script before building; `nixos-switch` runs it through
sudo with the target host name, so host-local root-only runtime files (such as
the Authelia domains and vLLM API key on `nixos-webapp-vm`) can be read during
evaluation. The checkout must be clean enough for the checks to cover the files
being built; untracked files are included in the formatting check.

Format with:

```bash
alejandra .
```

## Updating flake inputs

Inputs are namespaced by host (`<host>-nixpkgs`, `<host>-home-manager`, …).
From a host, run:

```bash
nixos-update-flake          # update only this host's inputs
nixos-update-flake --all    # update inputs for every host
```

The command pulls the repository, runs `nix flake update` for the selected
host-prefixed inputs, then rebuilds through `nixos-switch`.

Unprefixed shared inputs are intentionally frozen and are never touched by
`nixos-update-flake`:

`nixpkgs-cardwire`, `nixpkgs-libreoffice`, `nixpkgs-cadence`,
`nixpkgs-matlab`, `nixpkgs-synopsys`, `nixpkgs-box64`, `nixpkgs-xilinx`,
`nixos-23-11`, and `comfyui-nix`.

To move one of those, edit its URL/revision in `flake.nix`, update it
deliberately with `nix flake lock`, and re-test the affected package.

`nixos-switch` currently pulls, stages **all** working-tree changes, runs
`scripts/check.sh`, auto-commits and pushes anything staged, then switches.
Keep unrelated edits out of the checkout when rebuilding a machine.

## Adding or changing a host

1. Create or update `hosts/<name>/`.
2. Add `<name>-`-prefixed inputs and a `nixosConfigurations.<name>` entry in
   `flake.nix`.
3. Add `<name>` to `hostInputs` if the host uses host-specific aliases.

`nixos-update-flake` discovers host-prefixed inputs from the top-level
`flake.lock` using the host directories present in `hosts/`.

## Security notes

- No private keys, tokens, or generated certificates belong in the repository.
  Public CA certificates only are tracked under `modules/security/certs/` and
  `hosts/`.
- `nixos-gpu-host` sudo is passwordless for members of the `wheel` group by
  design; treat that host as trusted-network equipment and restrict access
  accordingly.

## Documentation

- [Documentation index](docs/README.md) — current runbooks and archived experiments.
- [Qwen4-35B-A3B on nixos-gpu-host](docs/qwen4-gpu-host.md) — gpu-unlock,
  vLLM 2080 Ti runtime, model weights, launch, and benchmark commands.
- [Model Control on nixos-gpu-host](docs/model-control-gpu-host.md) — universal
  model-control UI/API, runtime adapters, profiles, and deployment checks.
- Component manuals:
  [YSM Java](packages/ysm-java/README.md),
  [archived scripts](scripts/attic/README.md),
  [macOS VM notes](vms/macos/README.md).

## License

This repository is licensed under the
[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE), an MIT-style permissive
license that excludes Anthropic, PBC and its affiliates from all rights.
See [LICENSE](LICENSE) for the full terms. The SPDX identifier is
`LicenseRef-MITNC-1.0`.

Third-party components retain their own licenses; see the relevant upstream
projects and package definitions.
