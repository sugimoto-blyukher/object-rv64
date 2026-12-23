"""Compare ordered integer commits on a deterministic RV64IMC workload."""
import os
import random
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from host.socctl import Link, Op, load_elf, start
from integration import SimPort

SEED = 0x56434
ASSEMBLER = os.environ.get("XTOOLS", "riscv64-linux-gnu-")
TRACE = Path("build/rtl-commits.log")
SPIKE = Path("build/spike-commits.log")


def program():
    rng = random.Random(SEED)
    yield ".text\n.globl _start\n_start:"
    yield "li s0, 0x20010000"
    for reg in range(10, 28):
        yield f"li x{reg}, {rng.getrandbits(64):#x}"
    for op in ("div", "divu", "rem", "remu", "divw", "divuw", "remw", "remuw"):
        yield f"{op} a0, a1, zero"
    yield "li a1, -0x8000000000000000\nli a2, -1\ndiv a3, a1, a2\nrem a4, a1, a2"
    yield ".balign 8\nc.nop\nc.nop\nc.nop\n.option push\n.option norvc\naddi a0, a0, 1\n.option pop"
    ops = ("add", "sub", "xor", "or", "and", "sll", "srl", "sra", "slt", "sltu",
           "addw", "subw", "sllw", "srlw", "sraw", "mul", "mulh", "mulhsu", "mulhu",
           "mulw", "div", "divu", "rem", "remu", "divw", "divuw", "remw", "remuw")
    for _ in range(300):
        rd, rs1, rs2 = rng.choices(range(10, 28), k=3)
        if rng.randrange(6):
            op = rng.choice(ops)
            yield f"{op} x{rd}, x{rs1}, x{rs2}"
        else:
            offset = rng.randrange(32)*8 + 4
            yield f"sw x{rs1}, {offset}(s0)\nlw x{rd}, {offset}(s0)\nlwu x{rs2}, {offset}(s0)"
    yield "li t1, -1\nli t2, 7\nsd t1, (s0)"
    for width in ("w", "d"):
        yield f"lr.{width}.aq a0, (s0)\nsc.{width}.rl a1, t2, (s0)\nsc.{width} a2, t1, (s0)"
        for op in ("swap", "add", "and", "or", "xor", "min", "max", "minu", "maxu"):
            yield f"amo{op}.{width}.aqrl a0, t1, (s0)\nld a1, (s0)"
    yield "end: j end"


def main():
    source = Path("build/differential.S")
    source.write_text("\n".join(program()) + "\n")
    subprocess.run([ASSEMBLER+"as", "-march=rv64imac_zicsr_zifencei", "-mabi=lp64",
                    "-o", "build/differential.o", source], check=True)
    elf = "build/differential.elf"
    subprocess.run([ASSEMBLER+"ld", "-T", "firmware/tcm.ld", "-o", elf,
                    "build/differential.o"], check=True)
    subprocess.run(["spike", "--isa=rv64imac_zicsr_zifencei", "--priv=m",
                    "-m0x20000000:0x20000", "--instructions=950", "-l",
                    "--log-commits", f"--log={SPIKE}", elf], check=True)
    os.environ["SOC_TRACE"] = str(TRACE)
    port = SimPort("build/sim-single/Vsoc")
    try:
        link = Link(port)
        start(link, load_elf(link, elf))
        port.exchange("step 100000")
    finally:
        port.close()
    expected = []
    pattern = re.compile(r"core\s+0:\s+([013]) (0x[\da-f]+) \((0x[\da-f]+)\)(?: x\s*(\d+)\s+(0x[\da-f]+))?")
    memory = re.compile(r"\bmem (0x[\da-f]+)(?: (0x[\da-f]+))?")
    for line in SPIKE.read_text().splitlines():
        match = pattern.match(line)
        if not match:
            continue
        mode, pc, instruction, rd, value = match.groups()
        pc, instruction = int(pc, 16), int(instruction, 16)
        if pc < 0x20000000:
            continue
        mem = memory.findall(line)
        op, address, mask, wdata = 0, 0, 0, 0
        if mem:
            addr, store_value = mem[-1]  # AMOs list their read before their write.
            address = int(addr, 16)
            width = (1 << ((instruction >> 12) & 3) if instruction & 3 == 3 else
                     8 if (instruction >> 13) & 1 else 4)
            op = 2 if store_value else 1
            mask = ((1 << width) - 1) << (address & 7)
            wdata = int(store_value, 16) if store_value else 0
        expected.append((pc, instruction, 0, int(rd or 0), int(value or "0", 16),
                         int(mode), op, address, mask, wdata))
    actual = []
    for line in TRACE.read_text().splitlines():
        pc, instruction, trap, rd, value, mode, op, address, mask, wdata = (
            int(word, 16) for word in line.split())
        if pc < 0x20000000:
            continue
        writes = mask.bit_count()
        wdata = (wdata >> ((address & 7) * 8)) & ((1 << (writes * 8)) - 1)
        actual.append((pc, instruction, trap, rd, value if rd else 0, mode, op,
                       address if op else 0, mask if op else 0, wdata if op == 2 else 0))
    assert len(actual) >= len(expected) >= 400, (len(actual), len(expected))
    for index, (ref, rtl) in enumerate(zip(expected, actual)):
        assert ref == rtl, (index, tuple(map(hex,ref)), tuple(map(hex,rtl)))
    transactions = sum(commit[6] != 0 for commit in expected)
    print(f"PASS Spike {len(expected)} ordered commits and {transactions} memory transactions, seed {SEED:#x}")



if __name__ == "__main__":
    main()
