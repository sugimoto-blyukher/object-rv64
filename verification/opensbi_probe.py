"""Run the pinned OpenSBI generic FW_JUMP and a minimal S-mode ABI check."""
import argparse
import struct
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from host.socctl import Link, Op, start
from integration import SimPort

parser = argparse.ArgumentParser()
parser.add_argument("--sim", default="build/sim-linux-single/Vsoc")
parser.add_argument("--sbi", type=Path, required=True)
parser.add_argument("--dtb", type=Path, default=Path("build/linux/images/board.dtb"))
parser.add_argument("--timeout", type=float, default=600)
parser.add_argument("--upload", action="store_true", help="send the images through the framed simulated UART")
args = parser.parse_args()
port = SimPort(args.sim)
try:
    link = Link(port)
    link.request(Op.RESET_HOLD)
    begin = time.monotonic()
    for target, path in ((0x80000000, args.sbi),
                         (0x80200000, Path("build/sbi_handoff.bin")),
                         (0x88000000, args.dtb)):
        if args.upload:
            link.upload(target, path.read_bytes())
        else:
            port.preload_ddr(target, path)
    print(f"Prepared OpenSBI images in {time.monotonic()-begin:.2f} s", flush=True)
    start(link, 0x80000000, 0x88000000)
    deadline = time.monotonic() + args.timeout
    while time.monotonic() < deadline:
        if not link.events:
            link.receive()
        while link.events:
            kind, payload = link.events.popleft()
            if kind == Op.CONSOLE_OUT:
                sys.stdout.buffer.write(payload)
                sys.stdout.buffer.flush()
            if kind == Op.RESULT:
                assert struct.unpack_from("<I", payload)[0] == 0
                print("PASS OpenSBI FW_JUMP, hart ID, DTB pointer, satp, BASE ECALL and S-mode TIME interrupt")
                raise SystemExit(0)
    state = link.request(Op.STATUS)
    counts = struct.unpack("<5Q", link.request(Op.PERF))
    raise TimeoutError(f"no OpenSBI handoff result, status={state.hex()}, counters={counts}")
finally:
    port.close()
