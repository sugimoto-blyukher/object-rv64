"""Destructive DDR scratch-memory test. Run with the CPU held in reset."""
import argparse
import random
import struct
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from host.socctl import DDR, PERF, Link, Op, load_elf, start
from integration import SimPort, finish, read_range, reject

parser = argparse.ArgumentParser()
source = parser.add_mutually_exclusive_group(required=True)
source.add_argument("--sim")
source.add_argument("--port")
parser.add_argument("--baud", default=1000000, type=int)
path_test = parser.add_mutually_exclusive_group()
path_test.add_argument("--cache", action="store_true")
path_test.add_argument("--direct", action="store_true")
args = parser.parse_args()
if args.sim:
    port = SimPort(args.sim)
else:
    import serial
    port = serial.Serial(args.port, args.baud, timeout=0.02, exclusive=True)

try:
    link = Link(port)
    link.request(Op.RESET_HOLD)
    deadline = time.monotonic() + 10
    while True:
        info = link.info()
        if info["ddr_ready"]:
            break
        if time.monotonic() >= deadline:
            raise TimeoutError(f"DDR did not become ready: {info}")
        time.sleep(0.05)
    assert info["ddr_size"] == 256 << 20, info
    if args.cache or args.direct:
        assert info["tcm_size"] == 32 * 1024, info
        end_tcm = 0x20000000 + info["tcm_size"]
        link.upload(end_tcm - 1, b"\xa5")
        reject(link, Op.READ_MEM, struct.pack("<QH", end_tcm, 1), 2)
        reject(link, Op.WRITE_MEM, struct.pack("<Q", end_tcm - 1) + b"ab", 2)
        reject(link, Op.RUN, struct.pack("<QQ", end_tcm, 0), 2)
        assert read_range(link, end_tcm - 1, 1) == b"\xa5"
        start(link, load_elf(link, "build/linux-tcm/hello.elf"))
        finish(link, b"Hello from RV64 TCM!\r\n")
        link.request(Op.RESET_HOLD)
        print("PASS 32 KiB TCM bounds, non-aliasing and profile-linked ELF", flush=True)
    rng = random.Random(0xD3A750)
    base, end = DDR
    start_time = time.monotonic()
    patterns = {}
    for bit in range(64):
        word = (1 << bit).to_bytes(8, "little")
        patterns[base + bit*16] = word + bytes(x ^ 255 for x in word)
    for site, word in patterns.items():
        link.upload(site, word)
    for site, word in patterns.items():
        assert read_range(link, site, len(word)) == word, hex(site)
    sites = [base] + [base + (1 << i) for i in range(4, 28)] + [end - 16]
    sites += [base + rng.randrange((end-base)//1024)*1024 for _ in range(64)]
    samples = {site: rng.randbytes(16) for site in sites}
    for site, word in samples.items():
        link.upload(site, word)
    for site, word in samples.items():
        assert read_range(link, site, len(word)) == word, hex(site)
    link.upload(end-8192, rng.randbytes(8192))
    print(f"PASS walking bits, {len(samples)} address probes across 256 MiB and 8 KiB transfer with readback in {time.monotonic()-start_time:.3f} s", flush=True)
    if args.cache or args.direct:
        start(link, load_elf(link, "build/cache.elf"))
        counts = finish(link, b"", timeout=120)
        print("CPU DDR workload", dict(zip(PERF, counts)), flush=True)
        link.request(Op.HALT)
        assert int.from_bytes(read_range(link, base+0x10000, 8), "little") == 0xa55aaaaabbbbcccc
        link.request(Op.RESUME)
        link.request(Op.RESET_HOLD)
        print("PASS 256 KiB CPU DDR stress, dirty eviction, fence.i, graceful writeback and resume" if args.cache
              else "PASS 256 KiB direct CPU DDR stress, fence.i, halt, and resume", flush=True)
finally:
    port.close()
