#!/usr/bin/env python3
"""Collect non-system shared library dependencies into an AppDir via ldd."""

from collections import deque
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

# Based on AppImageCommunity/pkg2appimage excludelist plus Flutter/GTK/JNI skips.
EXCLUDED_LIBS = frozenset({
    # glibc & dynamic linker
    'ld-linux.so.2',
    'ld-linux-x86-64.so.2',
    'ld-linux-aarch64.so.1',
    'libc.so.6',
    'libm.so.6',
    'libmvec.so.1',
    'libdl.so.2',
    'libpthread.so.0',
    'librt.so.1',
    'libresolv.so.2',
    'libanl.so.1',
    'libBrokenLocale.so.1',
    'libcidn.so.1',
    'libthread_db.so.1',
    'libutil.so.1',
    'libnss_compat.so.2',
    'libnss_dns.so.2',
    'libnss_files.so.2',
    'libnss_hesiod.so.2',
    'libnss_nis.so.2',
    'libnss_nisplus.so.2',
    # Compiler runtime (must match host libGL/Mesa)
    'libstdc++.so.6',
    'libgcc_s.so.1',
    # Graphics / display / GPU driver stack
    'libGL.so.1',
    'libEGL.so.1',
    'libGLdispatch.so.0',
    'libGLX.so.0',
    'libOpenGL.so.0',
    'libglapi.so.0',
    'libdrm.so.2',
    'libgbm.so.1',
    'libxcb.so.1',
    'libxcb-dri2.so.0',
    'libxcb-dri3.so.0',
    'libX11.so.6',
    'libX11-xcb.so.1',
    'libwayland-client.so.0',
    'libICE.so.6',
    'libSM.so.6',
    # Audio / font / low-level system libraries
    # Note: libjack.so.0 and libpipewire-0.3.so.0 are intentionally NOT excluded
    # because libmpv/libavdevice directly DT_NEEDED them, while many desktop
    # installs do not ship JACK/PipeWire client libs by default.
    'libasound.so.2',
    'libfontconfig.so.1',
    'libfreetype.so.6',
    'libharfbuzz.so.0',
    'libfribidi.so.0',
    'libcom_err.so.2',
    'libexpat.so.1',
    'libgpg-error.so.0',
    'libgmp.so.10',
    'libusb-1.0.so.0',
    'libuuid.so.1',
    'libz.so.1',
    # Flutter bundle / GTK / Android-only JNI bridge
    'libapp.so',
    'libflutter_linux_gtk.so',
    'libgtk-3.so.0',
    'libjvm.so',
})

EXCLUDED_PREFIXES = ('ld-linux', 'libnss_')
LDD_LINE_RE = re.compile(r'^\s*(\S+)\s+=>\s+(.+?)(?:\s+\(0x[0-9a-fA-F]+\))?\s*$')
LDD_ABS_LINE_RE = re.compile(r'^\s*(/.+?)\s+\(0x[0-9a-fA-F]+\)\s*$')


def is_elf_file(path: Path) -> bool:
    if not path.is_file():
        return False
    try:
        with path.open('rb') as f:
            return f.read(4) == b'\x7fELF'
    except OSError:
        return False


def is_excluded(lib_name: str, excluded_names: set[str]) -> bool:
    return lib_name in excluded_names or lib_name.startswith(EXCLUDED_PREFIXES)


def _ldd_env() -> dict[str, str]:
    env = dict(os.environ)
    env['LC_ALL'] = 'C'
    # Avoid picking up libs from an outer AppImage (e.g. terminal/IDE host).
    if 'LD_LIBRARY_PATH' in env:
        filtered = [
            p for p in env['LD_LIBRARY_PATH'].split(os.pathsep)
            if p and not p.startswith('/tmp/.mount_')
        ]
        if filtered:
            env['LD_LIBRARY_PATH'] = os.pathsep.join(filtered)
        else:
            env.pop('LD_LIBRARY_PATH', None)
    return env


def parse_ldd_output(output: str, excluded_names: set[str]) -> dict[str, str]:
    """Return {soname: resolved_path} from ldd output, skipping excluded libs."""
    deps: dict[str, str] = {}
    for raw_line in output.splitlines():
        match = LDD_LINE_RE.match(raw_line)
        if match:
            soname = os.path.basename(match.group(1))
            resolved = match.group(2).strip()
        else:
            abs_match = LDD_ABS_LINE_RE.match(raw_line)
            if not abs_match:
                continue
            resolved = abs_match.group(1).strip()
            soname = os.path.basename(resolved)
        if is_excluded(soname, excluded_names):
            continue
        if resolved == 'not found':
            print(f'WARNING: {soname} not found, skipping', file=sys.stderr)
            continue
        if is_excluded(os.path.basename(resolved), excluded_names):
            continue
        deps[soname] = resolved
    return deps


def inspect_file(path: Path, excluded_names: set[str]) -> dict[str, str]:
    if not is_elf_file(path):
        return {}
    result = subprocess.run(
        ['ldd', path.as_posix()],
        capture_output=True,
        text=True,
        check=True,
        env=_ldd_env(),
    )
    return parse_ldd_output(result.stdout, excluded_names)


def collect_dependencies(bundle_dir: Path, appdir_root: Path) -> dict[str, Path]:
    bundle_lib_dir = bundle_dir / 'lib'
    bundle_own_libs = {p.name for p in bundle_lib_dir.iterdir() if p.is_file()}

    # GTK deps are generally available on host, so exclude them from the bundle.
    flutter_gtk = bundle_lib_dir / 'libflutter_linux_gtk.so'
    gtk_deps = set(inspect_file(flutter_gtk, set()).keys()) if flutter_gtk.is_file() else set()

    excluded_names = set(EXCLUDED_LIBS) | bundle_own_libs | gtk_deps

    initial_targets = [bundle_dir / 'matter'] + sorted(
        p for p in bundle_lib_dir.iterdir() if is_elf_file(p)
    )
    queue: deque[Path] = deque(initial_targets)
    visited: set[Path] = set()
    to_copy: dict[str, Path] = {}

    while queue:
        target = queue.popleft()
        try:
            canonical = target.resolve()
        except OSError:
            canonical = target
        if canonical in visited:
            continue
        visited.add(canonical)

        for soname, resolved in inspect_file(target, excluded_names).items():
            resolved_path = Path(resolved)
            try:
                resolved_canonical = resolved_path.resolve()
            except OSError:
                resolved_canonical = resolved_path
            if appdir_root in resolved_canonical.parents:
                continue
            if soname not in to_copy:
                to_copy[soname] = resolved_path
                queue.append(resolved_path)

    # sdl2-compat (Arch/Fedora) dlopen()s libSDL3.so.0 in its constructor instead of DT_NEEDED.
    sdl2_path = to_copy.get('libSDL2-2.0.so.0')
    if sdl2_path is not None and 'libSDL3.so.0' not in to_copy:
        sdl3_candidate = sdl2_path.parent / 'libSDL3.so.0'
        try:
            if sdl3_candidate.is_file() and b'libSDL3.so.0' in sdl2_path.read_bytes():
                to_copy['libSDL3.so.0'] = sdl3_candidate
        except OSError:
            pass

    return to_copy


def main() -> int:
    project_dir = Path(__file__).resolve().parent.parent
    appdir_root = Path(os.environ.get('APPDIR_ROOT', project_dir / 'build/custom/linux-appimage')).resolve()
    appdir_lib = appdir_root / 'opt' / 'matter' / 'lib'
    bundle_dir = Path(os.environ.get('BUNDLE_DIR', project_dir / 'build/linux/x64/release/bundle')).resolve()

    appdir_lib.mkdir(parents=True, exist_ok=True)
    deps = collect_dependencies(bundle_dir, appdir_root)

    for soname, src_path in sorted(deps.items()):
        dst_path = appdir_lib / soname
        if dst_path.exists():
            os.chmod(dst_path, 0o755)
        shutil.copy2(src_path, dst_path)
        # Ensure owner write permission before patchelf modifies RPATH.
        os.chmod(dst_path, 0o755)

    return 0


if __name__ == '__main__':
    raise SystemExit(main())
