#!/bin/bash
# Compiles the Blood core to Windows object files in build/obj. Runs on a Mac or Linux with blood
# and clang, so the PC needs neither. Copy build/obj and build/core.h over, then run build.bat.
set -e
cd "$(dirname "$0")/../core"; rm -rf ../build/ir ../build/obj; mkdir -p ../build/obj
blood build core --emit-ir --emit cdylib --target x86_64-pc-windows-msvc -o ../build/ir
blood build core --emit staticlib --emit-header ../build/core.h -o ../build/libcore.a
cd ../build/ir; F=$(sed -n 's/^cflags: //p' MANIFEST.txt)
for f in *.ll; do clang $F -c "$f" -o "../obj/$f.obj" & done; wait
ls ../obj | wc -l
