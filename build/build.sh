#!/bin/bash
# Builds ctl_full.c into a flat base-0 binary and runs sanity checks. Run from WSL.
set -e
cd "$(dirname "$0")"
SRC=ctl_full.c
CF="-m32 -Os -ffreestanding -fno-builtin -nostdlib -fomit-frame-pointer -fno-pic -fno-pie -fno-stack-protector -fcf-protection=none -fno-asynchronous-unwind-tables -fno-unwind-tables -fno-ident -fno-common -fno-reorder-functions -fno-toplevel-reorder -fno-tree-loop-distribute-patterns -fno-delete-null-pointer-checks -Wall -Wextra"
gcc $CF -c $SRC -o ctl.o
ld -m elf_i386 -T ctl.ld -nostdlib -o ctl.elf ctl.o 2>&1 | grep -v 'RWX' || true
objcopy --set-section-flags .bss=alloc,load,contents -O binary ctl.elf ctl.bin
nm -n ctl.elf > key_nm.txt
nm -n ctl.elf | awk '$2=="T"||$2=="t"{print $1, $3}' > key_funcs.txt
strip -s -o ctl_stripped.elf ctl.elf
objcopy --set-section-flags .bss=alloc,load,contents -O binary ctl_stripped.elf ctl_s.bin
cmp ctl.bin ctl_s.bin && echo "OK   strip leaves the flat binary identical"
rm -f ctl_s.bin ctl_stripped.elf
NF=$(wc -l < key_funcs.txt)
[ "$NF" -eq 41 ] && echo "OK   41 functions" || echo "FAIL function count is $NF, expected 41"
[ -z "$(nm -u ctl.elf)" ] && echo "OK   no undefined symbols" || { echo "FAIL undefined symbols:"; nm -u ctl.elf; }
objdump -d -M intel --no-show-raw-insn ctl.elf > ctl.dis
UNREF=$(awk 'NR==FNR{f[$1+0]=$2; a[tolower($1)]=$2; next} {if (match($0,/(call|jmp)[ \t]+[0-9a-f]+/)) {s=substr($0,RSTART,RLENGTH); sub(/.*[ \t]/,"",s); r[s]=1}} END{for (k in a) {x=k; sub(/^0+/,"",x); if (x=="") x="0"; if (!(x in r)) print a[k]}}' key_funcs.txt ctl.dis | sort | tr '\n' ' ')
echo "INFO never referenced by call/jmp: $UNREF"
echo "     expected: ctl_main pc_read_u16le pc_ref_spare"
grep -qiE 'xmm|call.*mem(cpy|set)' ctl.dis && echo "WARN simd or memcpy/memset found" || echo "OK   no simd, no memcpy/memset calls"
sha256sum $SRC ctl.elf ctl.bin | tee hashes.txt
printf 'ctl.bin size: %d bytes = 0x%x (use as Ghidra Length)\n' $(stat -c %s ctl.bin) $(stat -c %s ctl.bin)
