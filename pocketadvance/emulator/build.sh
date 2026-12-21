#!/bin/sh
# Compiles mGBA 0.10.5 to emulator.wasm. Needs Zig (tested with 0.17.1), Python 3 and the mGBA source code
# from https://github.com/mgba-emu/mgba/archive/refs/tags/0.10.5.tar.gz
# Usage: sh build.sh path/to/zig path/to/mgba-0.10.5
set -e
cd "$(dirname "$0")"
ZIG=$1; M=$2
python split.py "$M"
FLAGS="-DDISABLE_THREADING -DMGBA_STANDALONE -DMINIMAL_CORE=2 -DM_CORE_GBA -D_GNU_SOURCE -DNDEBUG -DHAVE_LOCALE
	-DHAVE_STRDUP -DHAVE_STRNDUP -DHAVE_LOCALTIME_R -DPATH_MAX=4096"
FILES="console.c version.c"
add() { for f in $2; do FILES="$FILES $M/src/$1/$f.c"; done; }
add core "bitmap-cache cache-set cheats config core directories input interface log map-cache mem-search rewind serialize sync tile-cache timing"
add gb audio
add gba "audio bios cheats core dma gba hle-bios input io memory overrides savedata serialize sharkport sio timer video"
add gba/cart "ereader gpio matrix vfame"
add gba/cheats "codebreaker gameshark parv3"
add gba/renderers "cache-set common software-bg software-mode0 software-obj video-software"
add gba/sio "gbp joybus"
add arm "arm decoder-arm decoder decoder-thumb isa-arm isa-thumb"
add util "circle-buffer configuration crc32 formatting gbk-table hash memory string table vfs patch patch-fast patch-ips patch-ups"
add util/vfs "vfs-mem vfs-fifo"
add third-party/inih ini
add third-party/blip_buf blip_buf
"$ZIG" cc -target wasm32-wasi -mexec-model=reactor -O3 -fwrapv -std=gnu11 -w -s $FLAGS -I"$M/include" -I"$M/src" \
	-I"$M/src/third-party/blip_buf" -Wl,-z,stack-size=1048576 \
	-o ${OUT:-../pack/assets/pocketadvance/holdmyitems/emulator.wasm} $FILES
