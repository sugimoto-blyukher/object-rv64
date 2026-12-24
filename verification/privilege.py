"""Load the Sv39 and privilege test through the management protocol."""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from host.socctl import Link, Op, load_elf, start
from integration import SimPort, finish

parser = argparse.ArgumentParser()
target = parser.add_mutually_exclusive_group()
target.add_argument("--sim", default="build/sim-privileged/Vsoc")
target.add_argument("--port")
parser.add_argument("--baud", type=int, default=1000000)
parser.add_argument("--ddr-page-tables", action="store_true")
args = parser.parse_args()
if args.port:
    import serial
    port = serial.Serial(args.port, args.baud, timeout=0.02, exclusive=True)
else:
    port = SimPort(args.sim)
try:
    link = Link(port)
    firmware = "build/int-privilege-ddr.elf" if args.ddr_page_tables else "build/int-privilege.elf"
    start(link, load_elf(link, firmware))
    print("PASS Sv39 1 GiB/2 MiB/4 KiB, A/D updates, ASID WARL, SFENCE.VMA, SUM, PMP priority, S-mode fault delegation, U-mode ECALL and split-page fetch fault", finish(link, b""))
    if args.ddr_page_tables:
        print("PASS Sv39 page-table walks and A/D writes through cached DDR")
    entry = load_elf(link, "build/int-interrupts.elf")
    link.request(Op.CONSOLE_IN, b"s")
    start(link, entry)
    print("PASS CLINT MSIP and timer, UART PLIC claim/complete, SEIP CSR writes, delegated SSIP", finish(link,b""))
finally:
    port.close()
