"""Upload boot images and exercise the original SoC through its framed console."""
import argparse
import struct
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from host.socctl import Link, Op, start
from integration import SimPort


def wait_for(link, expected, timeout):
    deadline = time.monotonic() + timeout
    output = bytearray()
    while time.monotonic() < deadline:
        if not link.events:
            link.receive()
        while link.events:
            op, data = link.events.popleft()
            if op == Op.FAULT:
                raise RuntimeError(f"hardware fault: {data.hex()}")
            if op == Op.CONSOLE_OUT:
                output.extend(data)
                sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
        if expected in output:
            return
        if b"Kernel panic - not syncing:" in output:
            raise RuntimeError("Linux panicked before reaching the requested console marker")
    state, reason, pc = struct.unpack("<BBQ", link.request(Op.STATUS))
    raise TimeoutError(f"console did not emit {expected!r} (state={state}, reason={reason}, pc={pc:#x})")


def enter(link, text, timeout):
    deadline = time.monotonic() + timeout
    for i in range(0, len(text), 16):
        while time.monotonic() < deadline:
            try:
                link.request(Op.CONSOLE_IN, text[i:i+16])
                break
            except RuntimeError as err:
                if getattr(err, "code", None) != 5:
                    raise
                link.receive()
        else:
            raise TimeoutError("console input remained busy")


def main():
    parser = argparse.ArgumentParser()
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--port")
    target.add_argument("--sim")
    parser.add_argument("--baud", type=int, default=1000000)
    parser.add_argument("--repeat", type=int, default=5)
    parser.add_argument("--until", help="stop after the specified console marker")
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--images", type=Path, default=Path("build/linux/images"))
    args = parser.parse_args()
    if args.sim:
        port = SimPort(args.sim)
    else:
        import serial
        port = serial.Serial(args.port, args.baud, timeout=0.02, exclusive=True)
    images = []
    for name, start_addr, limit in (("fw_jump.bin", 0x80000000, 0x80200000),
                                   ("Image", 0x80200000, 0x88000000),
                                   ("board.dtb", 0x88000000, 0x90000000)):
        image = (args.images / name).read_bytes()
        if not 0 < len(image) <= limit - start_addr:
            raise ValueError(f"invalid layout for {name}")
        images.append((start_addr, args.images / name, image))
    try:
        link = Link(port)
        for run in range(args.repeat):
            link.request(Op.RESET_HOLD)
            assert link.info()["ddr_ready"], "DDR not calibrated"
            begin = time.monotonic()
            for address, path, data in images:
                if args.sim:
                    port.preload_ddr(address, path)
                else:
                    link.upload(address, data)
            preparation = "simulator preload" if args.sim else "image upload and readback"
            print(f"Run {run+1}: {preparation} {time.monotonic()-begin:.3f} s", flush=True)
            begin = time.monotonic()
            start(link, 0x80000000, 0x88000000)
            if args.until:
                wait_for(link, args.until.encode(), args.timeout)
                print(f"Run {run+1}: console marker after {time.monotonic()-begin:.3f} s", flush=True)
                continue
            wait_for(link, b"login:", args.timeout)
            enter(link, b"root\n", args.timeout)
            wait_for(link, b"# ", args.timeout)
            print(f"Run {run+1}: RUN to shell {time.monotonic()-begin:.3f} s", flush=True)
            enter(link, b'uname -m; cat /proc/cpuinfo; free; '
                        b'test "$(uname -m)" = riscv64 && '
                        b'mount -t tmpfs tmpfs /mnt && echo ok > /mnt/check && '
                        b'/bin/sh -c "grep -qx ok /mnt/check" && sleep 1 && '
                        b'printf "SOC-LINUX-%s\\n" PASS\n', args.timeout)
            wait_for(link, b"SOC-LINUX-PASS", args.timeout)
            link.request(Op.HALT)
            link.request(Op.RESUME)
            enter(link, b'printf "SOC-RESUME-%s\\n" PASS\n', args.timeout)
            wait_for(link, b"SOC-RESUME-PASS", args.timeout)
    finally:
        port.close()


if __name__ == "__main__":
    main()
