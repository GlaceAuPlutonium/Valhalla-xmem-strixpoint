#!/bin/bash
# Builds Valhalla-xmem into VALHALLA_HOME (default: valhalla-xmem-home beside this repository).
#   valhalla/build.sh drivers    the patched RADV (Mesa 26.3.1) and vkd3d-proton (71cae091) from patches/
#                                (needs git, meson, ninja, python-mako, glslang, mingw-w64; a few minutes)
#   valhalla/build.sh            victory.exe, diagnostics profile (scripted keys, frame generation) -> bin/
#   valhalla/build.sh release    release profile with scripted keys (no frame generation)
# Options (environment):
#   TARGET_CPU=x86-64-v3|znver5|x86-64   code generation of victory.exe (default x86-64-v3: AVX2, as upstream's own
#                                        build.sh; this script had no target-cpu at all, i.e. baseline x86-64)
#   DIAG_FAST=1                          diag profile with thin LTO and one codegen unit (slower build, faster code)
#   MESA_MARCH=native                    drivers: build the patched RADV with -march=<this> (mesa is reconfigured)
# Each TARGET_CPU / DIAG_FAST combination gets its own cargo target folder, and its exe is also kept as
# bin/victory-<cpu>-<profile>.exe, so builds can be compared with `EXE=... valhalla/play.sh`.
# victory.exe is built for Windows with cargo-xwin (`cargo install cargo-xwin`; it fetches the
# Windows SDK on first use). Build output goes to VALHALLA_HOME/build, not into the source tree.
set -euo pipefail
REPO="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
H="${VALHALLA_HOME:-$(dirname "$REPO")/valhalla-xmem-home}"
case "$(readlink -f "$H")/" in "$REPO"/*) echo "VALHALLA_HOME must be outside the source tree"; exit 1;; esac
mkdir -p "$H/bin" "$H/drivers/vkd3d" "$H/build"
H="$(cd "$H" && pwd)"

if [ "${1:-diag}" = drivers ]; then
  D="$H/build/deps"; mkdir -p "$D"
  src() { # name url ref: a shallow checkout with patches/<name>.patch applied, and patches/<name>.<submodule>.patch
           # to a submodule (e.g. vkd3d.dxil-spirv.patch). When the patches change, they are applied again.
    local d="$D/$1" p="$REPO/patches/$1.patch" subs=() sub
    for sub in "$REPO/patches/$1".*.patch; do [ -f "$sub" ] && subs+=("$sub"); done
    local stamp="$3 $(cat "$p" ${subs[@]+"${subs[@]}"} | sha256sum)"
    [ -d "$d/.git" ] || { git init -q "$d"; git -C "$d" remote add origin "$2"; }
    [ "$(cat "$d/.git/valhalla-stamp" 2>/dev/null)" = "$stamp" ] && return
    echo "$1 $3: applying the patches"
    git -C "$d" fetch -q --depth 1 origin "$3"
    git -C "$d" submodule -q foreach --recursive 'git reset -q --hard || true'
    git -C "$d" reset -q --hard; git -C "$d" checkout -q --detach FETCH_HEAD
    git -C "$d" submodule update -q --init --recursive --depth 1
    git -C "$d" apply --index "$p"
    for sub in ${subs[@]+"${subs[@]}"}; do
      local name="${sub##*/}"; name="${name#*.}"; name="${name%.patch}"
      local path; path=$(git -C "$d" submodule -q foreach --recursive 'echo "$displaypath"' | awk -F/ -v n="$name" '$NF == n && !f {print; f = 1}')
      [ -n "$path" ] || { echo "submodule $name for $sub not found"; exit 1; }
      git -C "$d/$path" apply --index "$sub"
    done
    echo "$stamp" > "$d/.git/valhalla-stamp"
  }
  src mesa https://gitlab.freedesktop.org/mesa/mesa.git mesa-26.3.1
  [ -f "$D/mesa/build/build.ninja" ] || meson setup "$D/mesa/build" "$D/mesa" --prefix "$H/drivers/mesa" --buildtype release -Db_ndebug=true \
      -Dvulkan-drivers=amd -Dgallium-drivers= -Dplatforms=x11,wayland -Dllvm=disabled \
      -Dgles1=disabled -Dgles2=disabled -Dopengl=false -Dgbm=disabled -Dglx=disabled -Degl=disabled \
      -Dvideo-codecs= -Dvulkan-layers= -Dtools=
  if [ -n "${MESA_MARCH:-}" ]; then
    # Back up the generic driver once, so it can be put back: cp -a drivers/mesa-generic drivers/mesa
    [ -d "$H/drivers/mesa-generic" ] || [ ! -d "$H/drivers/mesa" ] || cp -a "$H/drivers/mesa" "$H/drivers/mesa-generic"
    meson configure "$D/mesa/build" -Dc_args="-march=$MESA_MARCH" -Dcpp_args="-march=$MESA_MARCH"
  fi
  nice -n 10 meson install -C "$D/mesa/build"
  src vkd3d https://github.com/HansKristian-Work/vkd3d-proton 71cae091b06571e51446cf2a937f0b04c237c04d
  [ -f "$D/vkd3d/build/build.ninja" ] || meson setup "$D/vkd3d/build" "$D/vkd3d" --cross-file "$D/vkd3d/build-win64.txt" \
      --buildtype release -Denable_tests=false -Denable_extras=false
  nice -n 10 meson compile -C "$D/vkd3d/build"
  x86_64-w64-mingw32-strip -o "$H/drivers/vkd3d/d3d12.dll" "$D/vkd3d/build/libs/d3d12/d3d12.dll"
  x86_64-w64-mingw32-strip -o "$H/drivers/vkd3d/d3d12core.dll" "$D/vkd3d/build/libs/d3d12core/d3d12core.dll"
  echo "drivers built in $H/drivers"
  exit
fi

TARGET_CPU="${TARGET_CPU:-x86-64-v3}"
export CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS="${CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS:-} -C target-cpu=$TARGET_CPU"
tag="$TARGET_CPU"
if [ "${DIAG_FAST:-0}" = 1 ] && [ "${1:-diag}" != release ]; then
  export CARGO_PROFILE_DIAG_LTO=thin CARGO_PROFILE_DIAG_CODEGEN_UNITS=1
  tag="$tag-fast"
fi
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$H/build/target-$tag}"
cd "$REPO"
if [ "${1:-diag}" = release ]; then
  cargo xwin build --locked --release -p victory --features keys --bins --target x86_64-pc-windows-msvc
  out="$CARGO_TARGET_DIR/x86_64-pc-windows-msvc/release/victory.exe"
  profile=release
else
  cargo xwin build --locked --profile diag -p victory --features diagnostics --bins --target x86_64-pc-windows-msvc
  out="$CARGO_TARGET_DIR/x86_64-pc-windows-msvc/diag/victory.exe"
  profile=diag
fi
cp "$out" "$H/bin/victory-$tag-$profile.exe"
cp "$out" "$H/bin/victory.exe"
echo "$H/bin/victory.exe built"
