#!/usr/bin/env bash
set -euo pipefail
out=$1
mkdir -p "$out"
rm -f "$out/timing-passed"
part=xc7s50csga324-1
share=$OPENXC7/share/nextpnr
top=arty
defines=
placer=${PLACER:-heap}
pnr_options=()
before_synth=
after_synth=
constraints=rtl/board/arty.xdc
params="chparam -set BAUD $BAUD -set CLOCK_HZ ${FREQ_MHZ}000000 -set FETCH_REUSE $FETCH_REUSE -set REGISTER_WRITEBACK $REGISTER_WRITEBACK arty"
sources="rtl/core/*.sv rtl/host/*.sv rtl/soc/*.sv rtl/board/arty.sv"
if [[ "$PROFILE" == linux-single || "$PROFILE" == ddr-diagnostic || "$PROFILE" == linux-uncached ]]; then
    bash rtl/board/vendor-ddr.sh
    vendor=build/vendor/openxc7-demos/ddr3-test-arty-s7
    top=arty_ddr3
    constraints=$vendor/arty_ddr3.xdc
    prepare_options=()
    if [[ "$PROFILE" == linux-single && "${DDR_TIMING:-1}" == 1 ]]; then
        prepare_options+=(--optimize-timing)
        placer=${PLACER:-static}
        pnr_options+=(--router2-slack-order --router2-bb-budget)
        # Map the DDR controller separately through ABC9, then expose its
        # mapped primitives to the board-wide placer and router.
        before_synth="
            hierarchy -top $top
            setattr -set keep_hierarchy 1 $top/controller
        "
        after_synth="
            setattr -unset keep_hierarchy $top/controller
            flatten
            opt_clean
        "
    fi
    python3 rtl/board/prepare-ddr.py "$vendor" "$out/vendor" "${prepare_options[@]}"
    cpu_enabled=1
    if [[ "$PROFILE" == ddr-diagnostic ]]; then cpu_enabled=0; fi
    caches=1
    if [[ "$PROFILE" == linux-uncached ]]; then caches=0; fi
    params="chparam -set BAUD $BAUD -set CPU_ENABLED $cpu_enabled -set ENABLE_CACHES $caches"
    params+=" -set ICACHE_SETS $ICACHE_SETS -set ICACHE_WAYS $ICACHE_WAYS"
    params+=" -set DCACHE_SETS $DCACHE_SETS -set DCACHE_WAYS $DCACHE_WAYS arty_ddr3"
    sources="rtl/core/*.sv rtl/host/*.sv rtl/soc/*.sv rtl/board/ddr_mailbox.sv rtl/board/arty_ddr3.sv $vendor/ddr3_phy.v $vendor/ddr3_top.v $vendor/clk_wiz_0.v $out/vendor/*.v"
    if [[ "$FREQ_MHZ" == 12 ]]; then
        defines="-D DDR_HOST_12"
        cat "$constraints" rtl/board/arty-ddr-12mhz.xdc > "$out/board.xdc"
        constraints="$out/board.xdc"
    fi
elif [[ "$FREQ_MHZ" == 12 ]]; then
    constraints=rtl/board/arty-12mhz.xdc
fi
yosys -Q -l "$out/synth.log" -q -p "
    read_verilog -sv $defines $sources
    $params
    $before_synth
    synth_xilinx -flatten -abc9 -arch xc7 -top $top
    $after_synth
    write_json $out/arty.json
" > "$out/synth-warnings.log" 2>&1
nextpnr-xilinx --device "$part" --chipdb "$share/himbaechel/xilinx/chipdb-xc7s50.bin" \
    --seed "$SEED" --placer "$placer" "${pnr_options[@]}" -o xdc="$constraints" --json "$out/arty.json" \
    -o fasm="$out/arty.fasm" --report "$out/report.json" > "$out/pnr.log" 2>&1
# A failed route can still emit FASM and a report. Assemble only after nextpnr
# succeeds and its final checks report no violations.
if grep -Eq '^ERROR:|^Warning: (Hold/min time violation|Max frequency.*FAIL)' "$out/pnr.log"; then
    exit 1
fi
bash rtl/board/assemble.sh "$out/arty"
touch "$out/timing-passed"
