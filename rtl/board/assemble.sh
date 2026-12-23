#!/usr/bin/env bash
set -euo pipefail
stem=$1
part=xc7s50csga324-1
db=${OPENXC7:-/opt/openxc7/current}/share/nextpnr/external/prjxray-db/spartan7
fasm2frames --db-root "$db" --part "$part" "$stem.fasm" "$stem.frames"
xc7frames2bit --part_file "$db/$part/part.yaml" --part_name "$part" \
    --frm_file "$stem.frames" --output_file "$stem.tmp.bit"
mv "$stem.tmp.bit" "$stem.bit"
