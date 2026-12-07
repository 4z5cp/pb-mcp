#!/bin/bash
# ---------------------------------------------------------------------------
# build.sh - one-command build for pbmcp (Linux and macOS).
#
# Usage:  build.sh             lint + compile pbmcp (native arch)
#         build.sh check       --check on the real tree
#         build.sh universal   (macOS) lint + compile arm64 & x64 + lipo + codesign
#
# Linux behavior stays unchanged (--thread --console).
# macOS scans /Applications/PureBasic*.app (preferring newest 6.x matching
# architecture), exports PUREBASIC_HOME, compiles with --thread --console,
# and applies ad-hoc codesign.
# ---------------------------------------------------------------------------
set -u
cd "$(dirname "$0")"

OS="$(uname -s)"

find_mac_bundle() {
  local want_arch="$1"
  local best_score=-1
  local best_res=""
  local dir app base lc sc ver_num

  if [ -n "${PUREBASIC_HOME:-}" ]; then
    local h="${PUREBASIC_HOME%/}"
    if [ -x "$h/compilers/pbcompiler" ]; then
      echo "$h"
      return 0
    fi
    if [ -x "$h/Contents/Resources/compilers/pbcompiler" ]; then
      echo "$h/Contents/Resources"
      return 0
    fi
  fi

  for dir in "/Applications" "$HOME/Applications"; do
    [ -d "$dir" ] || continue
    for app in "$dir"/PureBasic*.app; do
      [ -d "$app" ] || continue
      [ -x "$app/Contents/Resources/compilers/pbcompiler" ] || continue
      base="$(basename "$app")"
      lc="$(echo "$base" | tr '[:upper:]' '[:lower:]')"
      sc=0
      if [ "$want_arch" = "arm64" ]; then
        case "$lc" in
          *arm64*) sc=$((sc + 10000)) ;;
          *x64*|*x86_64*) ;;
          *) sc=$((sc + 5000)) ;;
        esac
      else
        case "$lc" in
          *x64*|*x86_64*) sc=$((sc + 10000)) ;;
          *arm64*) ;;
          *) sc=$((sc + 5000)) ;;
        esac
      fi
      ver_num="$(echo "$lc" | sed -nE 's/.*([0-9]+)\.([0-9]+).*/\1\2/p' | head -n 1)"
      if [ -n "$ver_num" ]; then
        sc=$((sc + 10#$ver_num))
      else
        sc=$((sc + 600))
      fi
      if [ "$sc" -gt "$best_score" ]; then
        best_score="$sc"
        best_res="$app/Contents/Resources"
      fi
    done
  done

  if [ -n "$best_res" ]; then
    echo "$best_res"
    return 0
  fi
  return 1
}

echo "build.sh: encoding lint - UTF-8 BOM required on all src/*.pb"
if ! bash tools/lint_encoding.sh; then
  echo "build.sh: lint FAILED - fix source encoding before compiling"
  exit 1
fi

SRC="$(pwd)/src/main.pb"
# PBMCP_OUT overrides the output path (make-dist.sh builds straight into
# dist/ so a running server cannot lock the target binary)
if [ -n "${PBMCP_OUT:-}" ]; then OUT="$PBMCP_OUT"; else OUT="$(pwd)/pbmcp"; fi

if [ "$OS" = "Darwin" ]; then
  HOST_ARCH="$(uname -m)"
  if [ "$HOST_ARCH" = "arm64" ]; then NATIVE_ARCH="arm64"; else NATIVE_ARCH="x64"; fi

  if [ "${1:-}" = "check" ]; then
    PB_RES="$(find_mac_bundle "$NATIVE_ARCH")" || {
      echo "build.sh: PureBasic .app not found in /Applications or PUREBASIC_HOME"
      exit 1
    }
    echo "build.sh: --check on \"$SRC\" ($PB_RES)"
    PUREBASIC_HOME="$PB_RES" exec "$PB_RES/compilers/pbcompiler" --check --console "$SRC"
  fi

  if [ "${1:-}" = "universal" ]; then
    PB_ARM="$(find_mac_bundle arm64)" || { echo "build.sh: arm64 PureBasic .app not found"; exit 1; }
    PB_X64="$(find_mac_bundle x64)" || { echo "build.sh: x64 PureBasic .app not found"; exit 1; }
    mkdir -p tmp
    OUT_ARM="$(pwd)/tmp/pbmcp-arm64-$$"
    OUT_X64="$(pwd)/tmp/pbmcp-x64-$$"
    echo "build.sh: compiling arm64 using $PB_ARM"
    PUREBASIC_HOME="$PB_ARM" "$PB_ARM/compilers/pbcompiler" --thread --console "$SRC" --output "$OUT_ARM" || { rm -f "$OUT_ARM" "$OUT_X64"; exit 1; }
    echo "build.sh: compiling x64 using $PB_X64"
    PUREBASIC_HOME="$PB_X64" "$PB_X64/compilers/pbcompiler" --thread --console "$SRC" --output "$OUT_X64" || { rm -f "$OUT_ARM" "$OUT_X64"; exit 1; }
    echo "build.sh: creating Universal Binary -> $OUT"
    lipo -create -output "$OUT" "$OUT_ARM" "$OUT_X64" || { rm -f "$OUT_ARM" "$OUT_X64"; exit 1; }
    rm -f "$OUT_ARM" "$OUT_X64"
    codesign --force --sign - "$OUT" || exit 1
    lipo -info "$OUT"
    echo "build.sh: OK - \"$OUT\""
    exit 0
  fi

  PB_RES="$(find_mac_bundle "$NATIVE_ARCH")" || {
    echo "build.sh: PureBasic .app not found in /Applications or PUREBASIC_HOME"
    exit 1
  }
  echo "build.sh: compiling \"$SRC\" ($PB_RES)"
  PUREBASIC_HOME="$PB_RES" "$PB_RES/compilers/pbcompiler" --thread --console "$SRC" --output "$OUT"
  RC=$?
  if [ $RC -ne 0 ] || [ ! -f "$OUT" ]; then
    echo "build.sh: compile FAILED"
    exit 1
  fi
  codesign --force --sign - "$OUT" || exit 1
  echo "build.sh: OK - \"$OUT\""
  exit 0
fi

# --- Linux path (unchanged) ------------------------------------------------
PBC=""
if [ -n "${PUREBASIC_HOME:-}" ] && [ -x "${PUREBASIC_HOME%/}/compilers/pbcompiler" ]; then
  PBC="${PUREBASIC_HOME%/}/compilers/pbcompiler"
fi
if [ -z "$PBC" ]; then
  for home in "$HOME/purebasic" /opt/purebasic /usr/local/purebasic; do
    if [ -x "$home/compilers/pbcompiler" ]; then
      PBC="$home/compilers/pbcompiler"
      break
    fi
  done
fi
if [ -z "$PBC" ] && command -v pbcompiler >/dev/null 2>&1; then
  PBC="$(command -v pbcompiler)"
fi
if [ -z "$PBC" ]; then
  echo "build.sh: pbcompiler not found - set PUREBASIC_HOME or install under ~/purebasic, /opt/purebasic or /usr/local/purebasic, or put pbcompiler on PATH"
  exit 1
fi

if [ "${1:-}" = "check" ]; then
  echo "build.sh: --check on \"$SRC\""
  exec "$PBC" --check --console "$SRC"
fi

echo "build.sh: compiling \"$SRC\" (--thread: required on Linux, see header)"
"$PBC" --thread --console "$SRC" --output "$OUT"
RC=$?
if [ $RC -ne 0 ] || [ ! -f "$OUT" ]; then
  echo "build.sh: compile FAILED"
  exit 1
fi
echo "build.sh: OK - \"$OUT\""
