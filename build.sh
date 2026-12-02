#!/usr/bin/env bash
# Build lavender. Usage: ./build.sh [debug|release|gen] [--only lavender|shell|ctl|tests]
set -euo pipefail
cd "$(dirname "$0")"
ROOT=$PWD
JAI=${JAI:-$HOME/jai/bin/jai-linux}
SYSROOT=$ROOT/vendor/sysroot
export LD_LIBRARY_PATH=$SYSROOT/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
mkdir -p build/obj build/gen build/shaders
[[ -f "$SYSROOT/usr/lib/libwlroots-0.20.so" ]] || ./scripts/vendor.sh
ln -sf libwlroots-0.20.so "$SYSROOT/usr/lib/libwlroots_0_20.so"   # see tools/fix_bindings.py

MODE=${1:-debug}
shift || true

CLIENT_XMLS=(/usr/share/wayland/wayland.xml protocols/xdg-shell.xml protocols/wlr-layer-shell-unstable-v1.xml
             protocols/cursor-shape-v1.xml protocols/tablet-v2.xml protocols/wlr-screencopy-unstable-v1.xml
             protocols/ext-session-lock-v1.xml)
SERVER_XMLS=(protocols/wlr-layer-shell-unstable-v1.xml protocols/wlr-output-power-management-unstable-v1.xml)

gen() {
  for x in "${SERVER_XMLS[@]}"; do wayland-scanner server-header "$x" "build/gen/$(basename "${x%.xml}")-protocol.h"; done
  python3 tools/gen_wayland_client.py bindings/wayland_client.jai "${CLIENT_XMLS[@]}"
  "$JAI" tools/gen_bindings.jai -quiet
  # `interface` is a Jai keyword; the generator does not rename it.
  python3 tools/fix_bindings.py bindings/wlroots.jai
  sed -i "/CLAY__ELEMENT_DEFINITION_LATCH/d" bindings/clay.jai
}

# --- C dependencies (cheap; rebuilt when sources are newer) ---
c_deps() {
  if [[ ! build/obj/libclay.a -nt vendor/clay/clay.h || src/c/clay_shim.c -nt build/obj/libclay.a ]]; then
    clang -O2 -fPIC -c src/c/clay_impl.c -o build/obj/clay_impl.o
    clang -O2 -fPIC -c src/c/clay_shim.c -o build/obj/clay_shim.o
    rm -f build/obj/libclay.a; ar rcs build/obj/libclay.a build/obj/clay_impl.o build/obj/clay_shim.o
  fi
  if [[ ! -f build/obj/libwlproto.a || build.sh -nt build/obj/libwlproto.a ]]; then
    objs=()
    for x in "${CLIENT_XMLS[@]:1}"; do
      n=$(basename "${x%.xml}")
      wayland-scanner private-code "$x" "build/gen/$n-protocol.c"
      clang -O2 -fPIC -c "build/gen/$n-protocol.c" -o "build/obj/$n-protocol.o"
      objs+=("build/obj/$n-protocol.o")
    done
    rm -f build/obj/libwlproto.a; ar rcs build/obj/libwlproto.a "${objs[@]}"
  fi
  for s in shaders/*.vert shaders/*.frag; do
    [[ -e "$s" ]] || continue
    out=build/shaders/$(basename "$s").spv
    if [[ ! "$out" -nt "$s" ]]; then glslc -O "$s" -o "$out"; fi
  done
}

case "$MODE" in
  gen) c_deps; gen ;;
  debug|release)
    [[ -f bindings/wlroots.jai ]] || gen
    c_deps
    "$JAI" build.jai -quiet - "$MODE" "$@"
    ;;
  *) echo "usage: $0 [debug|release|gen]"; exit 1 ;;
esac
