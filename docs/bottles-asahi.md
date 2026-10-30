# Bottles on aarch64 (Asahi) — muvm + cpak

`modules/packages/bottles-asahi.nix` is the whole integration: the
`programs.bottles-asahi` option and the `bottles-asahi` /
`bottles-asahi-install` wrappers, the ext4-backed cpak store, the FEX rootfs
setup and the patches that make the pieces agree. There is no separate package
file.

```bash
bottles-asahi-install     # first run: fetch Bottles into the guest store
bottles-asahi             # launch (GUI + Windows apps in the microVM)
bottles-asahi --install   # later: update Bottles
bottles-asahi --debug     # same, with GSK/GDK renderer tracing
```

## Why this shape

### There is no supported path to copy

Fedora Asahi Remix — the distro Asahi Linux itself supports — does **not**
support Bottles, or Windows apps outside Steam:

> "At this point, we do not support running Windows apps outside of Steam as
> non-proton Wine not yet work on Fedora. We are working on resolving the
> underlying [FEX issue](https://github.com/FEX-Emu/FEX/pull/4225)."
> — <https://docs.fedoraproject.org/en-US/fedora-asahi-remix/x86-support/>

The same page says Wayland is not supported inside the VM, and the muvm
announcement says Flatpak does not integrate with FEX/muvm.

Bottles itself:

| route | works here? |
| --- | --- |
| Flathub `com.usebottles.bottles` | **No** — x86_64 only (`org.gnome.Platform/x86_64/50`); the aarch64 request was closed *not planned*. |
| Fedora `bottles` package | Exists (`noarch`, 52.0), but it is an x86 desktop app: on aarch64 it needs FEX, which Fedora does not support for Wine yet. |
| nixpkgs `bottles` / `bottles-unwrapped` | **No** — fails to *evaluate* on `aarch64-linux`: `buildFHSEnv` with `multiArch = true` needs `pkgsi686Linux`, which does not exist outside x86. |
| cpak arm64 release | **Yes** — upstream's only arm64 packaging (Bottles 67.3: "Added the ARM64 Cpak package with Soda runner support"). |

So the integration has to be invented, on top of cpak.

### It runs under muvm

This host runs a **16 KiB page size** kernel (`getconf PAGESIZE` → 16384).
FEX needs 4 KiB pages, so Bottles and its Windows programs run inside muvm's
microVM with its own 4 KiB guest kernel — the mechanism `programs.steam-asahi`
uses. Inside muvm the GPU is not virgl/venus: muvm uses the **DRM native
context** for Asahi, so the guest runs the real `asahi` Mesa driver against the
host kernel driver.

### cpak needs a real filesystem inside the guest

cpak composes an application root with a rootless OverlayFS mount. The guest's
root is virtiofs (a FUSE-derived filesystem), and overlayfs refuses it as an
upperdir (`[FAIL] rootless OverlayFS: ... cannot mount overlay read-only`),
while cpak's `fuse-overlayfs` fallback is only taken on `EPERM`/`EACCES` and
`/dev/fuse` is `0600 root` in the guest. The module therefore puts cpak's whole
installation on a loop-mounted ext4 image:

1. The wrapper creates a sparse image at
   `~/.local/share/bottles-asahi/store.img` (64 GiB max, grown on demand) in
   the real `$HOME`, so installed applications survive VM restarts.
2. muvm's `-x` pre-command (root) attaches it (`losetup` → `mkfs.ext4` on the
   first run → `mount`) at `/run/bottles-asahi/store` and hands the mount to
   the invoking user.
3. `CPAK_INSTALLATION_PATH=/run/bottles-asahi/store/cpak` puts the store,
   layers, composed roots, cache and exports on ext4.

### FEX needs an x86-64 rootfs, and cpak cannot see it

x86-64 Windows programs run through FEX, which needs an x86-64 userland
(glibc, libX11, ...). Fedora passes erofs images to muvm, which composes a
**merged** rootfs in the guest: the host root with the image layered on top.
This module does the same:

* the Fedora rootfs is unpacked once (`packages/fex-rootfs.nix`), shared with
  `programs.steam-asahi` so the 1.29 GiB source is not downloaded twice;
* an erofs image is built from it at build time and passed to muvm as `-f`,
  with `-m` to request the merged layout;
* `FEX_ROOTFS=/run/fex-emu/rootfs` and `FEX_MERGEDROOTFS=1` tell FEX where the
  result is.

On NixOS the merge used to **panic** during boot: the host root and the Fedora
image disagree on top-level entry types (`/lib64` is a directory on NixOS and a
symlink on Fedora), and muvm's `mkdir_fex` treated the resulting `EEXIST` as
fatal. `modules/packages/muvm-merged-rootfs.patch` keeps the existing
"topmost layer wins" rule and accepts an entry that already exists.

cpak's sandbox also masks `/nix/store` and `/run`, which hides the FEX
interpreter's libraries and the merged rootfs. The module replaces the
manifest's narrow grants with a host-wide set:

```json
[{"path":"home","access":"read-write"},
 {"path":"/run/media","access":"read-write"},
 {"path":"/mnt","access":"read-write"},
 {"path":"host","access":"read-only"},
 {"path":"/nix/store","access":"read-only"},
 {"path":"/run/fex-emu","access":"read-only"}]
```

* `home` mounts the whole host home read-write at `/home/<user>`, so Wine's
  `Z:` drive and Bottles' file pickers see the real files. It also covers the
  manifest's `home/.local/share/bottles` and `icons` entries.
* `host` mounts the host root read-only at `/run/host`; cpak masks its own
  state inside the grant.
* `/run/media` and `/mnt` are read-write. The guest's `/run` is private, so
  the runtime symlinks `/run/media` to muvm's host view first; the mountpoint
  keeps the host's permissions (a mounted drive carries its own).

Because the whole home is writable from the sandbox, the cpak store image
(`~/.local/share/bottles-asahi/store.img`) is writable from inside it too — a
deliberate trade-off for full host access.

They are applied at install time and re-applied after an update, and on the
first launch of an existing store (marker
`/run/bottles-asahi/store/cpak/.bottles-fs-override`).

### No nested X server

cpak's `displayX11` isolation starts Xephyr for the app and runs the app in a
private IPC namespace. Xephyr has no DRI3, and X shared memory cannot cross the
namespace split, so GTK's GL renderer ends up presenting nothing: a pure black
window while Bottles is fully started (`MESA: error: Failed to attach to x11
shm` in the application log).

`modules/packages/cpak-host-display.patch` adds `CPAK_X11_HOST_DISPLAY=1`: the
app keeps muvm's display (`:1`), which is already the guest/host boundary, uses
its authority file directly, and skips cpak's x11-broker. DRI3 and the asahi
driver work again, GL renders, and there is no second window. This is why the
module's default GSK renderer is `gl`; `BOTTLES_GSK_RENDERER=cairo` is a
fallback.

### The library has to persist

cpak launches the app with `XDG_DATA_HOME` pointing at its own store, so
Bottles wrote its library into the container's writable layer, which cpak
deletes with the container. Every launch looked like a fresh install
("Library file not found"). The wrapper pre-creates the two mount points and
passes `--env XDG_DATA_HOME=$HOME/.local/share`, so bottles, prefixes and
`library.yml` live in the manifest's mapped, persistent directory.

### Fonts and locales

The cpak image ships DejaVu only, so CJK text in Bottles' UI (and in Wine
windows) rendered as boxes. The wrapper points fontconfig at the host's CJK
fonts through `FONTCONFIG_FILE` (a generated config that includes the image's
`/etc/fonts/fonts.conf`, adds Noto CJK, Sarasa Gothic, WQY, HarmonyOS Sans and
Unifont, and keeps a writable cache), and aliases the Windows font names that
applications ask for:

| Windows family | maps to |
| --- | --- |
| Microsoft YaHei, SimSun, SimHei, 微软雅黑, 宋体, … | Noto Sans CJK SC |
| Microsoft JhengHei, MingLiU, 微軟正黑體, … | Noto Sans CJK TC |
| MS Gothic, Meiryo, Yu Gothic, ＭＳ ゴシック, … | Noto Sans CJK JP |

Patterns carrying `lang=zh` prefer the SC face and `lang=ja` the JP face.

The image's locales are `en_US.utf8` and `zh_CN.utf8` only. The wrapper sets
`LOCALE_ARCHIVE` to NixOS's archive (visible under the `/nix/store` grant), so
`en_US.UTF-8`, `zh_CN.UTF-8` and `ja_JP.UTF-8` all resolve inside the bottle
(`locale -a` still lists only the image's directory-based locales, but
`setlocale` and the date output use the archive).

![CJK sample rendered by the bottle's Pango/Cairo](images/bottles-asahi-cjk.png)

### cpak's WAL is not crash-safe

Killing the microVM (or the machine going to sleep mid-write) leaves a torn
record in cpak's `containers` write-ahead log, after which every command fails
with `wal: corrupt entry in segment 0 ... unexpected EOF`. Container records
are per-run state, so the runtime drops that segment on startup; installed
applications and the `apps` database are untouched.

## Which runner

**Use Soda.** Bottles' Soda ARM64 runner is a native aarch64 Wine and runs x86
Windows programs through FEX. Verified: `7zr.exe` (x86) created an 844 KiB
`.7z` archive from inside a Soda bottle on this machine.

The x86_64 Wine runners (kron4ek, caffe, vaniglia, ...) install and report
`wine-11.20`, but cannot initialise a prefix: plain Wine under FEX needs the
work tracked in FEX-Emu/FEX#4225 — the same issue Fedora cites for not
supporting Wine outside Steam. This is not fixable in packaging.

The create dialog lists every installed runner; its default is the latest
Soda, and choosing an x86_64 Wine runner will get through configuration and
then fail at `wineboot` with "Wine prefix initialization failed" — that is the
upstream limit above, not a packaging bug. Proton runners are the other ones
worth trying: Valve's Proton carries its own FEX-compatible stack, which is
how Steam-on-Asahi runs Windows games.

## Where things live

| what | where |
| --- | --- |
| cpak store, layers, composed roots | ext4 image `~/.local/share/bottles-asahi/store.img`, mounted at `/run/bottles-asahi/store` in the guest |
| Bottles data, bottles, prefixes, library | real `$HOME/.local/share/bottles` |
| Bottles icons | real `$HOME/.local/share/icons` |
| FEX x86-64 userland | erofs built from the Fedora rootfs in the Nix store; merged at `/run/fex-emu/rootfs` in the guest |
| per-run microVM state | guest-private `/run`, discarded |

The 64 GiB image size is a maximum: the image is sparse, and only data actually
written occupies disk.

## Runtime details

* muvm exposes **X11 only**. The runtime clears `WAYLAND_DISPLAY`, pins
  `GDK_BACKEND=x11`, and sets `CPAK_X11_HOST_DISPLAY=1`.
* The guest PATH passed to muvm starts with the FEX package, because muvm
  registers the x86 binfmt handlers from `FEXInterpreter` on that PATH.
* A **session D-Bus** is started inside the guest; cpak's `desktop-bus-proxy`
  waits 3 s for its upstream.
* The wrapper holds an exclusive `flock` on
  `~/.local/share/bottles-asahi/.lock` for the guest's lifetime.
* `XDG_RUNTIME_DIR` is repointed at `$XDG_RUNTIME_DIR/bottles-asahi-muvm` so
  this microVM cannot collide with `steam-asahi`'s or `cadence-env`'s.
* The desktop entry is `com.usebottles.bottles.desktop` (Name "Bottles"),
  pointing at the wrapper. If cpak exports its own copy on install — with
  `Exec` set to its launcher, which would start Bottles outside muvm — the
  wrapper rewrites that copy's `Exec`/`TryExec` to
  `/run/current-system/sw/bin/bottles-asahi` after every launch and install.

## Caveats

* **File pickers and host integration are degraded.** cpak's file-chooser
  broker and desktop-dialog adapters are host services; the guest has no
  system authority.
* **Verified launch is not available** (`cpak install` warns: "no system
  authority is reachable"); enrollment is optional.
* **Performance** is FEX emulation inside a microVM, plus Wine. Bottles' UI
  itself runs on muvm's display with GL.
* **First launch is slow**: Bottles downloads its runner from its component
  catalog into the image.
* The system profile's `muvm` is *not* the patched one; only the wrapper uses
  the patched build. Running `muvm -m -f` by hand on NixOS still hits the
  merge panic.

## Status (2026-10)

Verified on the rebuilt macbook system:

* `bottles-asahi` launches Bottles as a normal window on muvm's display
  (`WM_CLASS bottles-real`), no Xephyr, GL renderer:

  ![Bottles running directly on muvm's display](images/bottles-asahi.png)

* A Soda bottle initialises completely (`drive_c/windows`, `Program Files`,
  `users`, ...).
* An x86 Windows program runs through the whole stack: `7zr.exe` archived
  `putty.exe` into `out.7z` (844 KiB) from inside the bottle.
* A GUI create with Soda succeeds. Selecting a kron4ek runner instead fails
  at prefix initialisation, as expected from the upstream Wine/FEX limit.
* The library and data persist in `~/.local/share/bottles` across launches.
* `nixosConfigurations.macbook` evaluates and switches; the package builds.

Not exercised yet: a GUI Windows game through DXVK (the `glx: failed to
create dri3 screen` line in Wine's GL probe is expected inside the sandbox;
DXVK's Vulkan path is separate).
