"""Protocol v1 transport and image loader."""
import argparse
import json
import os
import secrets
import select
import struct
import sys
import termios
import time
import tty
import zlib
from collections import deque
from enum import IntEnum
from pathlib import Path


class Op(IntEnum):
    PING = 1
    INFO = 2
    RESET_HOLD = 3
    WRITE_MEM = 4
    READ_MEM = 5
    RUN = 6
    HALT = 7
    STATUS = 8
    PERF = 9
    CONSOLE_IN = 10
    RESUME = 11
    ACK = 0x80
    NACK = 0x81
    CONSOLE_OUT = 0x90
    RESULT = 0x91
    FAULT = 0x92


ERRORS = ("", "malformed", "range", "state", "unsupported", "busy",
          "DDR not ready", "sequence conflict")
TCM = (0x20000000, 0x20020000)
DDR = (0x80000000, 0x90000000)
PERF = ("cycles", "retired", "branches", "taken_branches", "traps")


class Rejected(RuntimeError):
    def __init__(self, op, code):
        self.code = code
        super().__init__(f"{op.name}: {ERRORS[code] if 0 < code < len(ERRORS) else code}")


def encode(op, seq, data=b""):
    if len(data) > 1024:
        raise ValueError("oversized payload")
    raw = struct.pack("<BBHH", 1, op, seq, len(data)) + data
    raw += struct.pack("<I", zlib.crc32(raw))
    encoded = bytearray([0])
    code_at = 0
    for byte in raw:
        if byte:
            encoded.append(byte)
        if not byte or len(encoded) - code_at == 255:
            encoded[code_at] = len(encoded) - code_at
            code_at = len(encoded)
            encoded.append(0)
    encoded[code_at] = len(encoded) - code_at
    return bytes(encoded) + b"\0"


def decode(encoded):
    raw = bytearray()
    index = 0
    while index < len(encoded):
        code = encoded[index]
        end = index + code
        if not code or end > len(encoded) or 0 in encoded[index+1:end]:
            raise ValueError("invalid COBS block")
        raw.extend(encoded[index+1:end])
        index = end
        if code != 255 and index < len(encoded):
            raw.append(0)
    if not 10 <= len(raw) <= 1034:
        raise ValueError("invalid frame size")
    version, op, seq, size = struct.unpack_from("<BBHH", raw)
    if version != 1 or len(raw) != size + 10:
        raise ValueError("invalid header")
    if zlib.crc32(raw[:-4]) != struct.unpack_from("<I", raw, len(raw)-4)[0]:
        raise ValueError("invalid CRC")
    return op, seq, bytes(raw[6:-4])


class Link:
    def __init__(self, port, timeout=1, retries=4):
        self.port = port
        self.timeout = timeout
        self.retries = retries
        self.seq = secrets.randbelow(65535)
        self.buffer = bytearray()
        self.overflow = False
        self.frames = deque()
        self.events = deque()

    def receive(self):
        for byte in self.port.read(max(1, min(self.port.in_waiting, 4096))):
            if byte:
                if len(self.buffer) == 1039:
                    self.overflow = True
                if not self.overflow:
                    self.buffer.append(byte)
            else:
                if self.buffer and not self.overflow:
                    try:
                        op, seq, data = decode(self.buffer)
                        (self.events if seq == 65535 else self.frames).append((op, data) if seq == 65535 else (op, seq, data))
                    except ValueError:
                        pass
                self.buffer.clear()
                self.overflow = False

    def request(self, op, data=b""):
        seq = self.seq
        self.seq = (seq + 1) % 65535
        frame = encode(op, seq, data)
        for _ in range(self.retries + 1):
            self.port.write(frame)
            self.port.flush()
            deadline = time.monotonic() + self.timeout
            while time.monotonic() < deadline:
                while self.frames:
                    kind, got_seq, payload = self.frames.popleft()
                    if got_seq != seq or not payload or payload[0] != op:
                        continue
                    if kind == Op.ACK:
                        return payload[1:]
                    if kind == Op.NACK and len(payload) == 2:
                        raise Rejected(op, payload[1])
                self.receive()
        raise TimeoutError(f"{op.name}: no reply for sequence {seq}")

    def upload(self, address, data):
        for offset in range(0, len(data), 1016):
            chunk = data[offset:offset+1016]
            location = address + offset
            self.request(Op.WRITE_MEM, struct.pack("<Q", location) + chunk)
            readback = self.request(Op.READ_MEM, struct.pack("<QH", location, len(chunk)))
            if readback != chunk:
                raise ValueError(f"readback mismatch at {location:#x}")

    def info(self):
        return dict(zip(("clock_hz", "tcm_size", "ddr_size", "state", "ddr_ready"),
                        struct.unpack("<IIIBB", self.request(Op.INFO))))


def in_range(address, size, bounds):
    return size >= 0 and bounds[0] <= address < bounds[1] and size <= bounds[1] - address


def elf_image(path, tcm=TCM, ddr=DDR):
    from elftools.elf.elffile import ELFFile
    with open(path, "rb") as stream:
        file_size = os.fstat(stream.fileno()).st_size
        elf = ELFFile(stream)
        if (elf.elfclass != 64 or not elf.little_endian or elf["e_machine"] != "EM_RISCV"
                or elf["e_type"] != "ET_EXEC" or elf["e_flags"] & ~1):
            raise ValueError("expected a static ELF64 LE RISC-V LP64 executable")
        entry = elf["e_entry"]
        segments = []
        executable_entry = False
        for segment in elf.iter_segments():
            if segment["p_type"] in ("PT_DYNAMIC", "PT_INTERP"):
                raise ValueError("dynamic ELF is unsupported")
            if segment["p_type"] != "PT_LOAD" or segment["p_memsz"] == 0:
                continue
            addr, size, used = (segment[key] for key in ("p_paddr", "p_memsz", "p_filesz"))
            if (addr != segment["p_vaddr"] or used > size or segment["p_offset"] + used > file_size
                    or not any(in_range(addr, size, bounds) for bounds in (tcm, ddr))):
                raise ValueError(f"invalid PT_LOAD at {addr:#x}")
            if any(addr < start + length and start < addr + size for start, length, _ in segments):
                raise ValueError("overlapping PT_LOAD segments")
            if segment["p_flags"] & 1 and addr <= entry < addr + used:
                executable_entry = True
            segments.append((addr, size, segment.data()))
        if entry & 1 or not executable_entry:
            raise ValueError("invalid executable entry")
        return entry, sorted(segments)


def load_elf(link, path):
    info = link.info()
    tcm = TCM[0], TCM[0] + info["tcm_size"]
    ddr = DDR[0], DDR[0] + info["ddr_size"]
    entry, segments = elf_image(path, tcm, ddr)
    if any(addr >= DDR[0] for addr, _, _ in segments) and not info["ddr_ready"]:
        raise RuntimeError("DDR not ready")
    link.request(Op.RESET_HOLD)
    for addr, size, data in segments:
        link.upload(addr, data)
        for offset in range(len(data), size, 65536):
            link.upload(addr + offset, bytes(min(size - offset, 65536)))
    return entry


def start(link, entry, dtb=0):
    link.request(Op.RUN, struct.pack("<QQ", entry, dtb))


def boot_linux(link, args):
    images = [(0x80000000, 0x80200000, args.sbi),
              (0x80200000, 0x88000000, args.kernel),
              (0x88000000, 0x90000000, args.dtb)]
    loaded = []
    for address, end, path in images:
        data = Path(path).read_bytes()
        if not data or len(data) > end-address:
            raise ValueError(f"empty or overlapping image: {path}")
        loaded.append((address, path, data))
    link.request(Op.RESET_HOLD)
    if not link.info()["ddr_ready"]:
        raise RuntimeError("DDR not ready")
    begin = time.monotonic()
    for address, path, data in loaded:
        print(f"Uploading and verifying {path} ({len(data)} bytes)", file=sys.stderr)
        link.upload(address, data)
    print(f"Upload and readback took {time.monotonic()-begin:.2f} s", file=sys.stderr)
    start(link, images[0][0], images[-1][0])
    console(link)


def display_events(link):
    while link.events:
        kind, data = link.events.popleft()
        if kind == Op.CONSOLE_OUT:
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
        else:
            print(f"event {kind:#x} {data.hex()}", file=sys.stderr)


def console(link):
    fd = sys.stdin.fileno()
    prev = termios.tcgetattr(fd) if os.isatty(fd) else None
    pending = b""
    try:
        if prev is not None:
            tty.setraw(fd)
        while True:
            display_events(link)
            if not pending and select.select([fd], [], [], 0)[0]:
                pending = os.read(fd, 16)
                if not pending or b"\x1d" in pending:
                    return
            if pending:
                try:
                    link.request(Op.CONSOLE_IN, pending)
                    pending = b""
                except Rejected as err:
                    if err.code != 5:
                        raise
            link.receive()
    finally:
        if prev is not None:
            termios.tcsetattr(fd, termios.TCSADRAIN, prev)


def bench(link, args):
    if args.repeat < 1:
        raise ValueError("repeat must be positive")
    for run in range(args.repeat):
        entry = load_elf(link, args.file)
        start(link, entry)
        deadline = time.monotonic() + args.timeout
        while time.monotonic() < deadline:
            if not link.events:
                link.receive()
                continue
            kind, data = link.events.popleft()
            if kind == Op.CONSOLE_OUT:
                sys.stderr.buffer.write(data)
            if kind == Op.RESULT:
                code, *counts = struct.unpack("<I" + "Q"*len(PERF), data)
                print(json.dumps(dict(run=run+1, exit_code=code, **dict(zip(PERF, counts)))))
                if code:
                    raise RuntimeError(f"benchmark returned {code}")
                break
            if kind == Op.FAULT:
                raise RuntimeError(f"benchmark fault: {data.hex()}")
        else:
            raise TimeoutError("benchmark did not emit RESULT")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", required=True)
    parser.add_argument("--baud", type=int, default=1000000)
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name in ("ping", "info", "reset-hold", "status", "halt", "resume", "console"):
        sub.add_parser(name)
    sub.add_parser("load").add_argument("file")
    run = sub.add_parser("run")
    run.add_argument("--entry", type=lambda value: int(value, 0))
    run.add_argument("--dtb", type=lambda value: int(value, 0), default=0)
    sub.add_parser("perf").add_argument("--json", action="store_true")
    boot = sub.add_parser("boot-linux")
    for name in ("sbi", "kernel", "dtb"):
        boot.add_argument("--" + name, required=True)
    benchmark = sub.add_parser("bench")
    benchmark.add_argument("file")
    benchmark.add_argument("--repeat", type=int, default=5)
    benchmark.add_argument("--timeout", type=float, default=180)
    args = parser.parse_args()
    entry_cache = Path("build") / ("entry-" + args.port.encode().hex())
    try:
        import serial
        with serial.Serial(args.port, args.baud, timeout=0.02, write_timeout=2, exclusive=True) as port:
            link = Link(port)
            match args.cmd:
                case "info":
                    print(json.dumps(link.info()))
                case "status":
                    state, reason, pc = struct.unpack("<BBQ", link.request(Op.STATUS))
                    print(json.dumps(dict(state=state, reason=reason, pc=pc)))
                case "perf":
                    print(json.dumps(dict(zip(PERF, struct.unpack("<" + "Q"*len(PERF), link.request(Op.PERF))))))
                case "load":
                    entry_cache.unlink(missing_ok=True)
                    entry = load_elf(link, args.file)
                    entry_cache.parent.mkdir(parents=True, exist_ok=True)
                    entry_cache.write_text(hex(entry))
                    print(f"Entry {entry:#x}")
                case "run":
                    start(link, args.entry if args.entry is not None else int(entry_cache.read_text(), 0), args.dtb)
                case "boot-linux":
                    boot_linux(link, args)
                case "console":
                    console(link)
                case "bench":
                    bench(link, args)
                case _:
                    link.request(Op[args.cmd.upper().replace("-", "_")])
    except (OSError, ValueError, RuntimeError, ImportError, struct.error) as error:
        print(f"socctl: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0
