#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
BUNDLE_DEPS="${BUNDLE_DEPS:-1}"
APP_DIR="$ROOT/build/Vyro.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
FRAMEWORKS="$CONTENTS/Frameworks"
HELPERS="$CONTENTS/Helpers"

echo "==> Building Vyro ($CONFIG, arm64)..."
cd "$ROOT"
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
  export SDKROOT="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
fi
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-cache}"
SWIFTPM_CACHE="${SWIFTPM_CACHE:-/tmp/swiftpm-cache}"

swift build --disable-sandbox --cache-path "$SWIFTPM_CACHE" --arch arm64 -c "$CONFIG"
BIN_DIR="$(swift build --disable-sandbox --cache-path "$SWIFTPM_CACHE" --arch arm64 -c "$CONFIG" --show-bin-path)"

echo "==> Assembling Vyro.app..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES/Shaders" "$FRAMEWORKS" "$HELPERS"
cp "$BIN_DIR/Vyro" "$MACOS/Vyro"
chmod 755 "$MACOS/Vyro"
cp "$ROOT/Config/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/Resources/Shaders/"*.glsl "$RESOURCES/Shaders/"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

if [ "$BUNDLE_DEPS" = "1" ]; then
  FFMPEG_SRC="$(command -v ffmpeg || true)"
  FFPROBE_SRC="$(command -v ffprobe || true)"
  if [ -z "$FFMPEG_SRC" ] || [ -z "$FFPROBE_SRC" ]; then
    echo "ERROR: ffmpeg and ffprobe must be installed to bundle standalone helpers." >&2
    exit 1
  fi
  cp -L "$FFMPEG_SRC" "$HELPERS/ffmpeg"
  cp -L "$FFPROBE_SRC" "$HELPERS/ffprobe"
  chmod 755 "$HELPERS/ffmpeg" "$HELPERS/ffprobe"

  echo "==> Bundling recursive Homebrew dylibs into Contents/Frameworks..."
  python3 - "$MACOS/Vyro" "$HELPERS/ffmpeg" "$HELPERS/ffprobe" "$FRAMEWORKS" <<'PY'
import os
import re
import shutil
import subprocess
import sys
from collections import deque

vyro_bin, ffmpeg_bin, ffprobe_bin, frameworks_dir = sys.argv[1:5]

def is_system_lib(dep: str) -> bool:
    return (
        dep.startswith("/System/")
        or dep.startswith("/usr/lib/")
        or dep.startswith("/Library/Apple/")
    )

def otool_deps(path: str):
    out = subprocess.check_output(["otool", "-L", path], text=True)
    deps = []
    for line in out.splitlines()[1:]:
        m = re.match(r"^\s*(.+?)\s+\(compatibility version", line)
        if m:
            deps.append(m.group(1))
    return deps

def otool_rpaths(path: str):
    out = subprocess.check_output(["otool", "-l", path], text=True)
    rpaths = []
    lines = out.splitlines()
    for i, line in enumerate(lines):
        if "cmd LC_RPATH" in line:
            for j in range(i + 1, min(i + 5, len(lines))):
                m = re.match(r"^\s*path\s+(.+?)\s+\(offset", lines[j])
                if m:
                    rpaths.append(m.group(1))
                    break
    return rpaths

def otool_id(path: str):
    out = subprocess.check_output(["otool", "-D", path], text=True)
    lines = [l.strip() for l in out.splitlines()[1:] if l.strip()]
    return lines[0] if lines else None

def resolve_dep(dep: str, src_path: str, src_rpaths):
    if dep.startswith("/"):
        return dep if os.path.exists(dep) else None
    if dep.startswith("@loader_path/"):
        cand = os.path.normpath(os.path.join(os.path.dirname(src_path), dep[len("@loader_path/"):]))
        return cand if os.path.exists(cand) else None
    if dep.startswith("@rpath/"):
        rel = dep[len("@rpath/"):]
        for rp in src_rpaths:
            base = rp.replace("@loader_path", os.path.dirname(src_path)).replace("@executable_path", os.path.dirname(src_path))
            cand = os.path.normpath(os.path.join(base, rel))
            if os.path.exists(cand):
                return cand
        for fallback in ("/opt/homebrew/lib", "/opt/homebrew/opt/mpv/lib", "/opt/homebrew/opt/ffmpeg/lib"):
            cand = os.path.join(fallback, rel)
            if os.path.exists(cand):
                return cand
    return None

def run(cmd):
    subprocess.check_call(cmd)

# Map resolved realpath -> canonical filename in Frameworks/
real_to_name = {}
# Map canonical filename -> source realpath (to guard against basename collisions)
name_to_real = {}
# Map dest_path -> (source_realpath, source_rpaths, is_dylib)
items = {}

def ensure_dylib(dep: str, src_real: str, src_rpaths):
    resolved = resolve_dep(dep, src_real, src_rpaths)
    if not resolved:
        return None
    real = os.path.realpath(resolved)
    if is_system_lib(real):
        return None
    if real in real_to_name:
        return real_to_name[real]
    # Prefer the load-command basename (e.g., libmpv.2.dylib) when collision-free.
    preferred = os.path.basename(dep)
    if preferred in name_to_real and name_to_real[preferred] != real:
        preferred = os.path.basename(real)
    if preferred in name_to_real and name_to_real[preferred] != real:
        raise RuntimeError(f"Duplicate dylib basename collision: {preferred} ({name_to_real[preferred]} vs {real})")
    real_to_name[real] = preferred
    name_to_real[preferred] = real
    dest = os.path.join(frameworks_dir, preferred)
    shutil.copy2(real, dest)
    os.chmod(dest, 0o755)
    items[dest] = (real, otool_rpaths(real), True)
    queue.append(dest)
    return preferred

roots = [
    (vyro_bin, os.path.realpath(vyro_bin)),
    (ffmpeg_bin, os.path.realpath(subprocess.check_output(["which", "ffmpeg"], text=True).strip())),
    (ffprobe_bin, os.path.realpath(subprocess.check_output(["which", "ffprobe"], text=True).strip())),
]
queue = deque()
for dest, src_real in roots:
    items[dest] = (src_real, otool_rpaths(src_real), False)
    queue.append(dest)

# BFS: copy all transitive non-system dylibs and rewrite references to @rpath/<name>.
rewrites = {}
while queue:
    dest = queue.popleft()
    src_real, src_rpaths, is_dylib = items[dest]
    self_id = otool_id(src_real) if is_dylib else None
    changes = []
    for dep in otool_deps(dest):
        if is_dylib and self_id and dep == self_id:
            continue
        if is_system_lib(dep):
            continue
        if dep.startswith("/opt/homebrew/") or dep.startswith("/usr/local/") or dep.startswith("@rpath/") or dep.startswith("@loader_path/"):
            cname = ensure_dylib(dep, src_real, src_rpaths)
            if cname:
                target = f"@rpath/{cname}"
                if dep != target:
                    changes.append((dep, target))
    rewrites[dest] = changes

print(f"    Collected {len(real_to_name)} non-system dylibs.")

for dest, changes in rewrites.items():
    _, _, is_dylib = items[dest]
    if is_dylib:
        cname = os.path.basename(dest)
        run(["install_name_tool", "-id", f"@rpath/{cname}", dest])
    for old, new in changes:
        run(["install_name_tool", "-change", old, new, dest])

    # Clean old Homebrew/local rpaths and install bundle-relative rpath.
    cur_rpaths = otool_rpaths(dest)
    for rp in cur_rpaths:
        if rp.startswith("/opt/homebrew") or rp.startswith("/usr/local"):
            run(["install_name_tool", "-delete_rpath", rp, dest])
    needed_rpath = "@loader_path" if is_dylib else "@executable_path/../Frameworks"
    cur_rpaths_after = otool_rpaths(dest)
    if needed_rpath not in cur_rpaths_after:
        run(["install_name_tool", "-add_rpath", needed_rpath, dest])

# Verify zero /opt/homebrew or /usr/local references remain anywhere.
leaks = []
for dest in items:
    for dep in otool_deps(dest):
        if dep.startswith("/opt/homebrew") or dep.startswith("/usr/local"):
            leaks.append((os.path.basename(dest), dep))
    for rp in otool_rpaths(dest):
        if rp.startswith("/opt/homebrew") or rp.startswith("/usr/local"):
            leaks.append((os.path.basename(dest), f"RPATH:{rp}"))

if leaks:
    print("ERROR: External library leaks detected:", leaks, file=sys.stderr)
    sys.exit(1)

print("    Verified: 0 external /opt/homebrew or /usr/local references remain.")
PY

  echo "==> Signing bundled frameworks & helpers inside-out..."
  for dylib in "$FRAMEWORKS"/*.dylib; do
    codesign --force --sign - "$dylib"
  done
  codesign --force --sign - "$HELPERS/ffmpeg"
  codesign --force --sign - "$HELPERS/ffprobe"
  codesign --force --sign - "$MACOS/Vyro"
  codesign --force --sign - "$APP_DIR"
else
  echo "==> Ad-hoc signing Vyro.app (dev mode, linked to Homebrew dylibs)..."
  codesign --force --deep --sign - "$APP_DIR"
fi

echo "==> Verifying signature..."
codesign --verify --deep --strict "$APP_DIR"
echo "==> Done: $APP_DIR"
