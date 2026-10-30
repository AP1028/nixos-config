# Loaded through PYTHONPATH before Bottles starts (sitecustomize).
#
# Two things the upstream image does not do on Asahi:
#
# 1. A bottle created with a Proton runner gets its prefix from Bottles'
#    `wine wineboot`, which on this stack produces a prefix whose C: drive is
#    incomplete (wineboot's builtin exe lookup fails). Proton itself creates a
#    complete prefix by copying `files/share/default_pfx`; seed that instead.
#
# 2. x86 Wine under FEX needs FEX_ROOTFS/FEX_MERGEDROOTFS. Bottles filters the
#    system environment (`Limit_System_Environment`), so they never reach Wine
#    and every x86 process dies with "RootFS path set to ''". Inject them into
#    every command environment.
import os
import shutil
import sys

try:
    sys.path.insert(0, "/usr/share/bottles")
    from bottles.backend.managers.manager import Manager
    from bottles.backend.utils.manager import ManagerUtils
    from bottles.backend.utils.steam import SteamUtils
    from bottles.backend.wine.winecommand import WineCommand
except Exception:  # Bottles not importable yet; leave the app untouched.
    raise SystemExit

FEX_ENV = {
    "FEX_ROOTFS": "/run/fex-emu/rootfs",
    "FEX_MERGEDROOTFS": "1",
}


def _seed_prefix(runner_path, bottle_path):
    """Copy a complete Proton prefix over an incomplete bottle prefix."""
    source = os.path.join(runner_path, "files", "share", "default_pfx")
    if not os.path.isdir(source) or not bottle_path:
        return
    target = os.path.join(bottle_path, "drive_c", "windows", "system32", "cmd.exe")
    if os.path.exists(target):
        return
    try:
        shutil.copytree(source, bottle_path, dirs_exist_ok=True)
    except Exception:
        pass


def _is_proton(runner):
    try:
        return SteamUtils.is_proton(ManagerUtils.get_runner_path(runner))
    except Exception:
        return False


_original_get_env = WineCommand.get_env


def get_env(self, environment=None, return_steam_env=False, return_clean_env=False):
    env = _original_get_env(self, environment, return_steam_env, return_clean_env)
    if isinstance(env, dict):
        env.update(FEX_ENV)
    return env


WineCommand.get_env = get_env

_original_create_bottle = Manager.create_bottle


def create_bottle(self, *args, **kwargs):
    import inspect

    try:
        bound = inspect.signature(_original_create_bottle).bind(self, *args, **kwargs)
        name = bound.arguments.get("name")
        runner = bound.arguments.get("runner")
    except Exception:
        name = None
        runner = None

    result = _original_create_bottle(self, *args, **kwargs)

    try:
        if getattr(result, "status", False) and runner and _is_proton(runner):
            config = self.local_bottles.get(name)
            if config is not None:
                _seed_prefix(
                    ManagerUtils.get_runner_path(runner),
                    ManagerUtils.get_bottle_path(config),
                )
    except Exception:
        pass
    return result


Manager.create_bottle = create_bottle

_original_checks = Manager.checks


def checks(self, *args, **kwargs):
    result = _original_checks(self, *args, **kwargs)
    # Repair bottles created before this shim existed (or by a broken wineboot).
    try:
        for config in list(self.local_bottles.values()):
            if _is_proton(config.Runner):
                _seed_prefix(
                    ManagerUtils.get_runner_path(config.Runner),
                    ManagerUtils.get_bottle_path(config),
                )
    except Exception:
        pass
    return result


Manager.checks = checks
