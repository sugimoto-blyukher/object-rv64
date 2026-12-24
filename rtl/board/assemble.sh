#!/usr/bin/env bash
set -euo pipefail
stem=$1
part=xc7s50csga324-1
database=${OPENXC7:-/opt/openxc7/current}/share/nextpnr/external/prjxray-db
db=$database/spartan7
if grep -Eq '\.RAMB36\.BRAM36_(READ|WRITE)_WIDTH_B_1([[:space:]]|$)' "$stem.fasm"; then
    db=$(python3 rtl/board/prepare-spartan7-db.py "$database" "$stem.sp7-db")
fi
fasm2frames --db-root "$db" --part "$part" "$stem.fasm" "$stem.frames"
xc7frames2bit --part_file "$db/$part/part.yaml" --part_name "$part" \
    --frm_file "$stem.frames" --output_file "$stem.tmp.bit"
mv "$stem.tmp.bit" "$stem.bit"
