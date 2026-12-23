"""Prepare local, auditable source adaptations for the pinned DDR demo."""
import re
import sys
from pathlib import Path

source, destination = map(Path, sys.argv[1:])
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
