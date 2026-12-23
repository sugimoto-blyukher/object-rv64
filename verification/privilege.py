"""Load the Sv39 and privilege test through the management protocol."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from host.socctl import Link, Op, load_elf, start
from integration import SimPort, finish

port = SimPort("build/sim-privileged/Vsoc")
try:
    link = Link(port)
    start(link, load_elf(link, "build/int-privilege.elf"))
    print("PASS Sv39 1 GiB/2 MiB/4 KiB, A/D updates, ASID WARL, SFENCE.VMA, SUM, PMP priority, S-mode fault delegation, U-mode ECALL and split-page fetch fault", finish(link, b""))
    entry = load_elf(link, "build/int-interrupts.elf")
    link.request(Op.CONSOLE_IN, b"s")
    start(link, entry)
    print("PASS CLINT MSIP and timer, virtual UART PLIC claim/complete, delegated SSIP", finish(link,b""))
finally:
    port.close()
