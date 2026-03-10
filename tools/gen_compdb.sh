#!/usr/bin/env bash
#
# Generate a usable compile_commands.json for NuttX make builds.
# This script combines:
# 1) modular captures with correct working directories
# 2) a top-level raw capture for apps and unique files
# 3) a merge step that only imports unambiguous file paths from raw capture


set -euo pipefail


usage() {
  cat <<'EOF'
Usage: tools/gen_compdb.sh [options]


Options:
  -j, --jobs N         Parallel jobs passed to make (default: CPU count)
  -a, --apps-dir PATH  Apps directory (default: infer from .config / ../apps)
  -o, --output PATH    Output path (default: <nuttx>/compile_commands.json)
  -l, --link-root      Also create/update ../compile_commands.json symlink
  --keep-temp          Keep intermediate temp files
  -h, --help           Show this help


Example:
  ./tools/gen_compdb.sh -j8 -l
EOF
}


if ! command -v python3 >/dev/null 2>&1; then
  echo "Error: python3 not found" >&2
  exit 1
fi


if ! python3 -m compiledb -h >/dev/null 2>&1; then
  echo "Error: python3 module 'compiledb' is not available" >&2
  echo "Install it with: pip install compiledb" >&2
  exit 1
fi


TOPDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
APPS_DIR="${APPSDIR:-}"
OUTPUT="$TOPDIR/compile_commands.json"
LINK_ROOT=0
KEEP_TEMP=0


while [[ $# -gt 0 ]]; do
  case "$1" in
    -j|--jobs)
      JOBS="$2"
      shift 2
      ;;
    -j*)
      JOBS="${1#-j}"
      if [[ -z "$JOBS" ]]; then
        echo "Error: invalid -j argument" >&2
        exit 1
      fi
      shift
      ;;
    -a|--apps-dir)
      APPS_DIR="$2"
      shift 2
      ;;
    -o|--output)
      OUTPUT="$2"
      shift 2
      ;;
    -l|--link-root)
      LINK_ROOT=1
      shift
      ;;
    --keep-temp)
      KEEP_TEMP=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done


if [[ ! -f "$TOPDIR/.config" ]]; then
  echo "Error: $TOPDIR/.config not found. Run configure/build first." >&2
  exit 1
fi


if [[ "$OUTPUT" != /* ]]; then
  OUTPUT="$TOPDIR/$OUTPUT"
fi


if [[ -z "$APPS_DIR" ]]; then
  cfg_apps="$(sed -n 's/^CONFIG_APPS_DIR=\"\(.*\)\"/\1/p' "$TOPDIR/.config" | head -n1)"
  if [[ -n "$cfg_apps" ]]; then
    if [[ "$cfg_apps" == /* ]]; then
      APPS_DIR="$cfg_apps"
    else
      APPS_DIR="$(cd "$TOPDIR" && cd "$cfg_apps" 2>/dev/null && pwd || true)"
    fi
  fi
fi


if [[ -z "$APPS_DIR" ]]; then
  if [[ -d "$TOPDIR/../apps" ]]; then
    APPS_DIR="$(cd "$TOPDIR/../apps" && pwd)"
  elif [[ -d "$TOPDIR/../nuttx-apps" ]]; then
    APPS_DIR="$(cd "$TOPDIR/../nuttx-apps" && pwd)"
  else
    APPS_DIR="$TOPDIR/dummy"
  fi
fi


if [[ ! -d "$APPS_DIR" ]]; then
  echo "Error: apps directory not found: $APPS_DIR" >&2
  exit 1
fi


arch_include="$(readlink -f "$TOPDIR/include/arch" 2>/dev/null || true)"
arch_name=""
if [[ -n "$arch_include" ]]; then
  arch_name="$(basename "$(dirname "$arch_include")")"
fi
if [[ -z "$arch_name" ]]; then
  arch_name="$(sed -n 's/^CONFIG_ARCH=\"\(.*\)\"/\1/p' "$TOPDIR/.config" | head -n1)"
fi
if [[ -z "$arch_name" ]]; then
  echo "Error: failed to detect ARCH from include/arch or .config" >&2
  exit 1
fi


ARCH_SRC="$TOPDIR/arch/$arch_name/src"
if [[ ! -d "$ARCH_SRC" ]]; then
  echo "Error: arch source directory does not exist: $ARCH_SRC" >&2
  exit 1
fi


BOARD_SRC=""
if [[ -e "$ARCH_SRC/board" ]]; then
  BOARD_SRC="$(readlink -f "$ARCH_SRC/board" 2>/dev/null || true)"
fi


TMP_MOD="$(mktemp "${TMPDIR:-/tmp}/nuttx_mod_compdb.XXXXXX.json")"
TMP_RAW="$(mktemp "${TMPDIR:-/tmp}/nuttx_raw_compdb.XXXXXX.json")"


cleanup() {
  if [[ "$KEEP_TEMP" -eq 0 ]]; then
    rm -f "$TMP_MOD" "$TMP_RAW"
  else
    echo "Temp files kept:" >&2
    echo "  $TMP_MOD" >&2
    echo "  $TMP_RAW" >&2
  fi
}
trap cleanup EXIT


run_compdb() {
  echo "[compdb] $*"
  python3 -m compiledb "$@"
}


echo "[info] TOPDIR    : $TOPDIR"
echo "[info] APPS_DIR  : $APPS_DIR"
echo "[info] ARCH      : $arch_name"
echo "[info] ARCH_SRC  : $ARCH_SRC"
echo "[info] BOARD_SRC : ${BOARD_SRC:-<none>}"
echo "[info] OUTPUT    : $OUTPUT"
echo "[info] JOBS      : $JOBS"


# 1) Modular captures with valid directories.
run_compdb -n -f -o "$TMP_MOD" -d "$TOPDIR/sched" \
  make -C sched TOPDIR="$TOPDIR" libsched.a EXTRAFLAGS=-D__KERNEL__ -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$TOPDIR/drivers" \
  make -C drivers TOPDIR="$TOPDIR" libdrivers.a EXTRAFLAGS=-D__KERNEL__ -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$TOPDIR/boards" \
  make -C boards TOPDIR="$TOPDIR" libboards.a EXTRAFLAGS=-D__KERNEL__ -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$ARCH_SRC" \
  make -C "$ARCH_SRC" TOPDIR="$TOPDIR" libarch.a EXTRAFLAGS=-D__KERNEL__ -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$TOPDIR/fs" \
  make -C fs TOPDIR="$TOPDIR" libfs.a EXTRAFLAGS=-D__KERNEL__ -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$TOPDIR/binfmt" \
  make -C binfmt TOPDIR="$TOPDIR" libbinfmt.a EXTRAFLAGS=-D__KERNEL__ -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$TOPDIR/libs/libc" \
  make -C libs/libc TOPDIR="$TOPDIR" libc.a EXTRAFLAGS= -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$TOPDIR/mm" \
  make -C mm TOPDIR="$TOPDIR" libmm.a EXTRAFLAGS= -j"$JOBS"
run_compdb -n -o "$TMP_MOD" -d "$TOPDIR/libs/libxx" \
  make -C libs/libxx TOPDIR="$TOPDIR" libxx.a EXTRAFLAGS= -j"$JOBS"


if [[ -n "$BOARD_SRC" && -d "$BOARD_SRC" ]]; then
  run_compdb -n -o "$TMP_MOD" -d "$BOARD_SRC" \
    make -C "$ARCH_SRC" -C board TOPDIR="$TOPDIR" libboard.a EXTRAFLAGS=-D__KERNEL__ -j"$JOBS"
fi


# 2) Top-level raw capture (disable strict path checks).
run_compdb -n -S -f -o "$TMP_RAW" make -j"$JOBS"


# 3) Merge: keep all modular entries, then add only unique raw entries.
python3 - "$TOPDIR" "$TMP_MOD" "$TMP_RAW" "$OUTPUT" <<'PY'
import json
import os
import sys
from functools import lru_cache


root = os.path.dirname(sys.argv[1])  # workspace root (parent of nuttx)
mod_path = sys.argv[2]
raw_path = sys.argv[3]
out_path = sys.argv[4]


mod = json.load(open(mod_path))
raw = json.load(open(raw_path))


all_sources = []
for base, _, names in os.walk(root):
    for name in names:
        if name.endswith((".c", ".cc", ".cpp", ".cxx", ".S", ".s")):
            all_sources.append(os.path.normpath(os.path.join(base, name)))




@lru_cache(maxsize=None)
def candidates(token):
    if os.path.isabs(token):
        p = os.path.normpath(token)
        return [p] if os.path.exists(p) else []


    suffix = "/" + token
    matched = [p for p in all_sources if p.endswith(suffix)]
    if not matched:
        base = os.path.basename(token)
        matched = [p for p in all_sources if os.path.basename(p) == base]
    return matched




def abs_file(entry):
    file = entry["file"]
    if os.path.isabs(file):
        return os.path.normpath(file)
    return os.path.normpath(os.path.join(entry["directory"], file))




entries = []
seen = set()


for e in mod:
    p = abs_file(e)
    if p in seen:
        continue
    seen.add(p)
    entries.append(e)


added = 0
skipped_ambiguous = 0
for e in raw:
    cands = candidates(e["file"])
    if len(cands) != 1:
        if len(cands) > 1:
            skipped_ambiguous += 1
        continue


    p = cands[0]
    if p in seen:
        continue


    old_file = e["file"]
    e2 = dict(e)
    e2["directory"] = os.path.dirname(p)
    e2["file"] = p
    if isinstance(e2.get("arguments"), list):
        e2["arguments"] = [p if a == old_file else a for a in e2["arguments"]]


    seen.add(p)
    entries.append(e2)
    added += 1


os.makedirs(os.path.dirname(out_path), exist_ok=True)
with open(out_path, "w") as f:
    json.dump(entries, f, indent=2)
    f.write("\n")


missing = 0
for e in entries:
    p = abs_file(e)
    if not os.path.exists(p):
        missing += 1


print(f"[merge] total={len(entries)} added_from_raw={added} "
      f"skipped_ambiguous={skipped_ambiguous} missing={missing}")
PY


if [[ "$LINK_ROOT" -eq 1 ]]; then
  ROOTDIR="$(cd "$TOPDIR/.." && pwd)"
  LINK_PATH="$ROOTDIR/compile_commands.json"
  TARGET_REL="$(basename "$TOPDIR")/$(basename "$OUTPUT")"


  if [[ -e "$LINK_PATH" && ! -L "$LINK_PATH" ]]; then
    echo "[warn] $LINK_PATH exists and is not a symlink, skip linking"
  else
    ln -sfn "$TARGET_REL" "$LINK_PATH"
    echo "[info] Linked $LINK_PATH -> $TARGET_REL"
  fi
fi


echo "[done] Generated: $OUTPUT"
