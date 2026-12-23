#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
out="$root/build/linux"
jobs=${JOBS:-4}
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1736467200}
export KBUILD_BUILD_USER=rv64-soc KBUILD_BUILD_HOST=arty-s7-50 KBUILD_BUILD_VERSION=1
export KBUILD_BUILD_TIMESTAMP="$(date -u -d "@$SOURCE_DATE_EPOCH" '+%a %b %e %T UTC %Y')"

mkdir -p "$out/src" "$out/images" "$out/downloads"
fetch() {
    local project=$1 version=$2 url=$3 digest=$4
    local archive="$out/downloads/$project-$version.tar"
    local source="$out/src/$project-$version"
    if [[ ! -d "$source" ]]; then
        if [[ ! -s "$archive" ]]; then
            curl --retry 3 -fL "$url" -o "$archive.part"
            mv "$archive.part" "$archive"
        fi
        printf "%s  %s\n" "$digest" "$archive" | sha256sum -c -
        mkdir -p "$source.pending"
        tar xf "$archive" --strip-components=1 -C "$source.pending"
        mv "$source.pending" "$source"
    fi
}
make -C "$root" build/linux/images/board.dtb
fetch buildroot 2025.02.1 https://buildroot.org/downloads/buildroot-2025.02.1.tar.xz a3216907e7ce1bbd38413e20b0861641b160ecc40dd7b598febb7f12984b3206
fetch linux 6.12.10 https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.10.tar.xz 4a516e5ed748537a73cb42ec47fbbeb6df8b1298e8892c29c0e91de79095b297
fetch opensbi 1.6 https://github.com/riscv-software-src/opensbi/archive/refs/tags/v1.6.tar.gz d11702103f177a2914e94eec57ce5ed820296d874f6b6525c4482e55d71a3667

br="$out/src/buildroot-2025.02.1"
linux="$out/src/linux-6.12.10"
sbi="$out/src/opensbi-1.6"
brout="$out/buildroot"
make -C "$br" O="$brout" BR2_DEFCONFIG="$root/os/configs/buildroot.defconfig" defconfig
grep -qx 'BR2_RISCV_ABI_LP64=y' "$brout/.config"
grep -qx 'BR2_RISCV_ISA_RVC=y' "$brout/.config"
# Old gnulib in the pinned host m4 predates C23's default attributes.
m4mk="$br/package/m4/m4.mk"
if ! grep -q '^HOST_M4_CONF_ENV.*gnu17' "$m4mk"; then
    sed -i '/^\$(eval \$(host-autotools-package))/i HOST_M4_CONF_ENV += CFLAGS="$(HOST_CFLAGS) -std=gnu17"' "$m4mk"
fi
m4_config="$brout/build/host-m4-1.4.19/lib/Makefile"
if [[ -f "$m4_config" ]] && ! grep -q '^CFLAGS = .*gnu17' "$m4_config"; then
    make -C "$br" O="$brout" -j"$jobs" host-m4-reconfigure
fi
# Keep the host package compiler in C17 mode. GMP's probe also relies on
# the traditional interpretation of an empty function parameter list.
make -C "$br" O="$brout" -j"$jobs" \
    HOST_CFLAGS="-O2 -std=gnu17 -I$brout/host/include" \
    HOST_CXXFLAGS="-O2 -I$brout/host/include"

cross="$brout/host/bin/riscv64-buildroot-linux-musl-"
test -x "${cross}gcc"
verify_elf() {
    local report=$1
    shift
    "${cross}readelf" -h -A "$@" > "$report"
    grep -q 'soft-float ABI' "$report"
    if grep -Eq 'hard-float ABI|Tag_RISCV_arch:.*_(f|d|v)[0-9]' "$report"; then
        printf 'Unsupported attributes in %s\n' "$report" >&2
        exit 1
    fi
}
verify_elf "$out/images/busybox.attributes" "$brout/target/bin/busybox"

cp "$root/os/configs/opensbi.defconfig" "$sbi/platform/generic/configs/arty_s7_50_defconfig"
make -C "$sbi" O="$out/opensbi" CROSS_COMPILE="$cross" PLATFORM=generic \
    PLATFORM_DEFCONFIG=arty_s7_50_defconfig \
    PLATFORM_RISCV_ISA=rv64imac_zicsr_zifencei PLATFORM_RISCV_ABI=lp64 \
    FW_TEXT_START=0x80000000 FW_JUMP=y FW_JUMP_ADDR=0x80200000 \
    FW_JUMP_FDT_ADDR=0x88000000 -j"$jobs"
fw="$out/opensbi/platform/generic/firmware"
verify_elf "$out/images/opensbi.attributes" "$fw/fw_jump.elf"
cp "$fw/fw_jump.bin" "$out/images/"

make -C "$br" O="$brout" -j"$jobs" host-bison host-flex \
    HOST_CFLAGS="-O2 -std=gnu17 -I$brout/host/include" \
    HOST_CXXFLAGS="-O2 -I$brout/host/include"
export PATH="$brout/host/bin:$PATH" M4="$brout/host/bin/m4"
kargs=(ARCH=riscv CROSS_COMPILE="$cross" O="$out/kernel")
make -C "$linux" "${kargs[@]}" KCONFIG_ALLCONFIG="$root/os/configs/linux.miniconfig" allnoconfig
# Direct CPIO unpacking avoids spending the boot verification window in inflate.
"$linux/scripts/config" --file "$out/kernel/.config" \
    --set-str INITRAMFS_SOURCE "$brout/images/rootfs.cpio" \
    --disable INITRAMFS_COMPRESSION_GZIP --enable INITRAMFS_COMPRESSION_NONE
make -C "$linux" "${kargs[@]}" olddefconfig
grep -qx '# CONFIG_FPU is not set' "$out/kernel/.config"
for feature in MMU BINFMT_ELF BLK_DEV_INITRD INITRAMFS_COMPRESSION_NONE RISCV_SBI RISCV_TIMER SIFIVE_PLIC SERIAL_OF_PLATFORM SERIAL_8250_CONSOLE; do
    grep -qx "CONFIG_$feature=y" "$out/kernel/.config"
done
make -C "$linux" "${kargs[@]}" -j"$jobs" Image
grep -hoE -- '-m(arch|abi)=[a-zA-Z0-9_]+' \
    "$out/kernel/arch/riscv/kernel/.head.o.cmd" "$out/kernel/init/.main.o.cmd" |
    sort -u > "$out/images/linux.flags"
diff -u <(printf '%s\n' '-mabi=lp64' '-march=rv64imac_zicsr_zifencei') "$out/images/linux.flags"
verify_elf "$out/images/linux.attributes" "$out/kernel/vmlinux"
cp "$out/kernel/arch/riscv/boot/Image" "$out/images/"
python3 - "$out/images" <<'PY'
from pathlib import Path
import sys
directory = Path(sys.argv[1])
for name, limit in (("fw_jump.bin", 0x200000), ("Image", 0x7e00000), ("board.dtb", 0x8000000)):
    size = (directory / name).stat().st_size
    if not 0 < size <= limit:
        raise SystemExit(f"{name}: invalid size {size} for configured boot layout")
    print(f"{name}: {size} bytes")
PY
