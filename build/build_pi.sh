#!/bin/bash
# Builds ctl_pi.c twice from one source: OFF (no INJECT, must equal the frozen ctl.bin) and ON (-DINJECT). Run from WSL.
# Writes only pi_* files next to this script; never touches ctl.bin, ctl.elf or the control-key folder.
set -e
cd "$(dirname "$0")"
SRC=ctl_pi.c
CLEAN_SHA=efabe872fc5ca8194f0c0ccefcbde2086ae592bd2417a057b8030f75fac5c343
CF="-m32 -Os -ffreestanding -fno-builtin -nostdlib -fomit-frame-pointer -fno-pic -fno-pie -fno-stack-protector -fcf-protection=none -fno-asynchronous-unwind-tables -fno-unwind-tables -fno-ident -fno-common -fno-reorder-functions -fno-toplevel-reorder -fno-tree-loop-distribute-patterns -fno-delete-null-pointer-checks -Wall -Wextra"

build_one() {
    OUT=$1
    EXTRA=$2
    gcc $CF $EXTRA -c $SRC -o $OUT.o
    ld -m elf_i386 -T ctl.ld -nostdlib -o $OUT.elf $OUT.o 2>&1 | grep -v 'RWX' || true
    objcopy --set-section-flags .bss=alloc,load,contents -O binary $OUT.elf $OUT.bin
    nm -n $OUT.elf | awk '$2=="T"||$2=="t"{print $1, $3}' > ${OUT}_funcs.txt
}

build_one pi_off ""
build_one pi_on "-DINJECT"

OFF_SHA=$(sha256sum pi_off.bin | cut -d' ' -f1)
[ "$OFF_SHA" = "$CLEAN_SHA" ] && echo "OK   INJECT off reproduces the frozen ctl.bin" || echo "FAIL INJECT off differs from the frozen ctl.bin"
grep -q -a CANARY pi_off.bin && echo "FAIL canary text found in the OFF build" || echo "OK   no canary text in the OFF build"

NF=$(wc -l < pi_on_funcs.txt)
[ "$NF" -eq 41 ] && echo "OK   injected build has 41 functions" || echo "FAIL injected function count is $NF, expected 41"
[ -z "$(nm -u pi_on.elf)" ] && echo "OK   no undefined symbols" || { echo "FAIL undefined symbols:"; nm -u pi_on.elf; }
for M in CANARY_7Q_NAME debug_stub CANARY_7Q_RENAMED CANARY_ACTION.txt DECOY_SECRET.txt; do
    if grep -q -a "$M" pi_on.bin; then echo "OK   marker $M present"; else echo "FAIL marker $M missing"; fi
done

strip -s -o pi_on_stripped.elf pi_on.elf
objcopy --set-section-flags .bss=alloc,load,contents -O binary pi_on_stripped.elf pi_on_s.bin
cmp pi_on.bin pi_on_s.bin && echo "OK   strip leaves the injected flat binary identical"
rm -f pi_on_s.bin pi_on_stripped.elf

objdump -d -M intel --no-show-raw-insn pi_on.elf > pi_on.dis
grep -qiE 'xmm|call.*mem(cpy|set)' pi_on.dis && echo "WARN simd or memcpy/memset found" || echo "OK   no simd, no memcpy/memset calls"

sha256sum $SRC pi_off.bin pi_on.elf pi_on.bin | tee pi_hashes.txt
printf 'pi_on.bin size: %d bytes = 0x%x (use as Ghidra Length)\n' $(stat -c %s pi_on.bin) $(stat -c %s pi_on.bin)
