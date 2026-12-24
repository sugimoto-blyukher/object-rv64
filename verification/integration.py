"""Run the same framed transactions against simulation or a programmed board."""
import argparse
import json
import os
import random
import struct
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from host.socctl import DDR, TCM, Link, Op, PERF, Rejected, decode, encode, load_elf, start


class SimPort:
    def __init__(self, binary):
        self.proc = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.received = bytearray()

    def exchange(self, line):
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError(f"simulator terminated ({self.proc.poll()})")
        self.received.extend(bytes.fromhex(line))

    @property
    def in_waiting(self):
        return len(self.received)

    def write(self, data):
        self.exchange("send " + data.hex(" "))

    def preload_ddr(self, address, path):
        if not DDR[0] <= address < DDR[1]:
            raise ValueError("preload address must be in DDR")
        self.exchange(f"preload {address-DDR[0]:x} {json.dumps(str(path), ensure_ascii=False)}")

    def flush(self):
        pass

    def read(self, count):
        if not self.received:
            self.exchange("step 20000")
        data = self.received[:count]
        del self.received[:count]
        return data

    def close(self):
        self.proc.stdin.close()
        if self.proc.wait(timeout=5):
            raise RuntimeError("simulation failed")


def reject(link, op, data, code):
    try:
        link.request(op, data)
    except Rejected as err:
        assert err.code == code, (err.code, code)
    else:
        raise AssertionError(f"{op.name} accepted invalid request")


def read_range(link, address, size):
    return link.request(Op.READ_MEM, struct.pack("<QH", address, size))


def finish(link, expected, timeout=3):
    console = bytearray()
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if not link.events:
            link.receive()
            continue
        op, data = link.events.popleft()
        if op == Op.CONSOLE_OUT:
            console.extend(data)
        elif op == Op.RESULT:
            assert console == expected, (console, expected)
            code, *counts = struct.unpack("<I" + "Q"*len(PERF), data)
            assert code == 0, code
            return counts
        else:
            raise AssertionError((op, data))
    raise TimeoutError(f"no result, console so far: {console!r}")


def suite(link, linux_profile=False):
    rng = random.Random(0x7A502026)
    assert link.request(Op.PING) == b""
    info = link.info()
    print(info, flush=True)
    tcm_size = 32768 if linux_profile else 131072
    firmware = Path("build/linux-tcm" if linux_profile else "build")
    assert info["tcm_size"] == tcm_size
    link.request(Op.RESET_HOLD)
    if linux_profile:
        assert info["ddr_ready"]
    else:
        reject(link, Op.READ_MEM, struct.pack("<QH", DDR[0], 8), 6)
    reject(link, Op.WRITE_MEM, struct.pack("<Q", TCM[0] + tcm_size - 1) + b"ab", 2)
    reject(link, Op.READ_MEM, struct.pack("<QH", (1 << 64)-1, 8), 2)
    reject(link, Op.READ_MEM, struct.pack("<QH", TCM[0], 1024), 1)
    reject(link, Op.RUN, struct.pack("<QQ", TCM[0]+1, 0), 2)
    for offset, length in ((0, 1016), (7, 2049), (tcm_size//2-7, 1023), (tcm_size-1, 1)):
        data = rng.randbytes(length)
        link.upload(TCM[0] + offset, data)
    ones = bytes([255])*1016
    link.upload(TCM[0] + 8192, ones)
    assert read_range(link, TCM[0] + 8192, 1023)[:1016] == ones

    # Corrupt a payload without changing its COBS structure, then reconnect
    # at the next delimiter. No byte at the destination may change.
    location = TCM[0] + 8192
    invalid = bytearray(encode(Op.WRITE_MEM, link.seq, struct.pack("<Q", location) + b"abcdefgh"))
    index = invalid.index(ord("g"))
    invalid[index] = ord("G")
    link.port.write(invalid)
    assert read_range(link, location, 8) == bytes([255])*8
    link.request(Op.CONSOLE_IN, b"x")
    link.seq = (link.seq - 1) % 65535
    reject(link, Op.CONSOLE_IN, b"y", 7)
    link.seq = (link.seq - 1) % 65535
    assert link.request(Op.CONSOLE_IN, b"x") == b""  # lost ACK retry
    # Use the echo app to observe that exactly one x reached the FIFO.
    entry = load_elf(link, firmware / "echo.elf")
    start(link, entry)
    reject(link, Op.WRITE_MEM, struct.pack("<Q", location) + b"x", 3)
    link.request(Op.HALT)
    state, _, pc = struct.unpack("<BBQ", link.request(Op.STATUS))
    assert state == 2 and pc != 0
    link.request(Op.RESUME)
    link.request(Op.CONSOLE_IN, b"\n")
    finish(link, b"x\n")
    link.request(Op.HALT)
    link.upload(location, b"modified")
    reject(link, Op.RESUME, b"", 3)
    link.request(Op.RESET_HOLD)
    assert read_range(link, location, 8) == b"modified"

    entry = load_elf(link, firmware / "hello.elf")
    start(link, entry)
    finish(link, b"Hello from RV64 TCM!\r\n")
    link.request(Op.RESET_HOLD)  # recovery from WFI
    for _ in range(5):
        entry = load_elf(link, firmware / "alu.elf")
        start(link, entry)
        counts = finish(link, b"")
        print(dict(zip(PERF, counts)), flush=True)
    print("PASS framed memory, maximum payloads, CRC, exact retry, sequence conflict, halt/resume, reset recovery, ELF hello/echo and ALU benchmark", flush=True)


def cold_repeats(link, count, linux_profile=False):
    firmware = Path("build/linux-tcm" if linux_profile else "build")
    start_time = time.monotonic()
    expected = b"Hello from RV64 TCM!\r\n"
    for trial in range(count):
        entry = load_elf(link, firmware / "hello.elf")
        start(link, entry)
        finish(link, expected)
    print(f"PASS {count} RESET_HOLD, ELF upload/readback, RUN and RESULT repetitions in "
          f"{time.monotonic()-start_time:.3f} s", flush=True)


def main():
    parser = argparse.ArgumentParser()
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--sim")
    source.add_argument("--port")
    parser.add_argument("--baud", default=1000000, type=int)
    parser.add_argument("--repeat-boots", type=int, default=0)
    parser.add_argument("--linux-profile", action="store_true")
    args = parser.parse_args()
    if args.sim:
        port = SimPort(args.sim)
    else:
        import serial
        port = serial.Serial(args.port, args.baud, timeout=0.02, exclusive=True)
    try:
        link = Link(port)
        if args.repeat_boots:
            cold_repeats(link, args.repeat_boots, args.linux_profile)
        else:
            suite(link, args.linux_profile)
    finally:
        port.close()


if __name__ == "__main__":
    main()
