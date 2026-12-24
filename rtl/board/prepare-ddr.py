"""Prepare local, auditable source adaptations for the pinned DDR demo."""
import argparse
import re
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("source", type=Path)
parser.add_argument("destination", type=Path)
parser.add_argument("--optimize-timing", action="store_true")
args = parser.parse_args()
source, destination = args.source, args.destination
destination.mkdir(parents=True, exist_ok=True)
clock = (source / "clk_wiz_0_clk_wiz.v").read_text()
clock, edits = re.subn(r"IBUF clkin1_ibufg\s*\(\.O \(clk_in1_clk_wiz_0\),\s*\.I \(clk_in1\)\);",
                      "assign clk_in1_clk_wiz_0 = clk_in1;", clock)
assert edits == 1
(destination / "clk_wiz_0_clk_wiz.v").write_text(clock)

controller = (source / "ddr3_controller.v").read_text()
controller, edits = re.subn(r"for\s*\(\s*index\s*=", "for (integer index =", controller)
assert edits > 20
(destination / "ddr3_controller.v").write_text(controller)

if args.optimize_timing:
    patch = Path(__file__).with_name("ddr3-timing.patch").resolve()
    subprocess.run(
        ["git", "apply", "--no-index", "--whitespace=nowarn", str(patch)],
        cwd=destination,
        check=True,
    )
