"""Check the timing changes against the pinned DDR controller for the Arty S7-50."""
from pathlib import Path
import subprocess
import sys

vendor = Path("build/vendor/openxc7-demos/ddr3-test-arty-s7")
out = Path("build/ddr-equivalence")
subprocess.run(["bash", "rtl/board/vendor-ddr.sh"], check=True)
for name, options in (("gold", []), ("gate", ["--optimize-timing"])):
    subprocess.run(
        [sys.executable, "rtl/board/prepare-ddr.py", str(vendor), str(out / name), *options],
        check=True,
    )

# Expose the original bit-offset representation as an equivalence point.
# Its value follows the invariant that calibration advances in whole bytes.
gate = out / "gate/ddr3_controller.v"
controller = gate.read_text()
needle = '    (* mark_debug = "true" *) reg[2:0] data_start_byte[LANES-1:0];'
assert controller.count(needle) == 1
gate.write_text(controller.replace(needle, needle + """
    (* keep *) wire [6:0] data_start_index[LANES-1:0];
    for (genvar lane = 0; lane < LANES; lane = lane + 1) begin: formal_byte_offset
        assign data_start_index[lane] = {1'b0, data_start_byte[lane], 3'b000};
    end
""", 1))

parameters = {
    "ROW_BITS": 14, "COL_BITS": 10, "BA_BITS": 3, "DQ_BITS": 8, "LANES": 2,
    "CONTROLLER_CLK_PERIOD": 12, "DDR3_CLK_PERIOD": 3, "ODELAY_SUPPORTED": 0,
    "AUX_WIDTH": 16, "WB2_ADDR_BITS": 32, "WB2_DATA_BITS": 32,
    "OPT_LOWPOWER": 1, "OPT_BUS_ABORT": 1, "MICRON_SIM": 0, "TEST_DATAMASK": 1,
}
settings = " ".join(f"-set {parameter} {value}" for parameter, value in parameters.items())
script = out / "proof.ys"
with script.open("w") as commands:
    for name in ("gold", "gate"):
        commands.write(f"""
read_verilog -sv {out / name / 'ddr3_controller.v'}
chparam {settings} ddr3_controller
hierarchy -top ddr3_controller
proc
opt_expr
memory_map
opt_clean
rename ddr3_controller {name}
""")
        if name == "gold":
            commands.write("design -stash gold\n")
    commands.write("""
design -copy-from gold gold
equiv_make gold gate equiv
hierarchy -top equiv
equiv_simple
equiv_induct -seq 2
equiv_status -assert
""")
subprocess.run(["yosys", "-Q", "-s", str(script)], check=True)
