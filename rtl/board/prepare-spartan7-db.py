"""Supply the missing RAMB36 port-B width bits in the pinned Spartan-7 database."""
from pathlib import Path
import shutil
import sys

database, destination = map(Path, sys.argv[1:])
spartan = database / "spartan7"
additions = {}

for side in ("l", "r"):
    filename = f"segbits_bram_{side}.db"

    def features(family):
        return dict(line.split(maxsplit=1) for line in (database / family / filename).read_text().splitlines())

    installed = features("spartan7")
    required = {f"BRAM_{side.upper()}.RAMB36.BRAM36_{op}_WIDTH_B_1" for op in ("READ", "WRITE")}
    missing = sorted(required - installed.keys())
    if not missing:
        continue

    artix = features("artix7")
    kintex = features("kintex7")
    mask = set((spartan / f"mask_bram_{side}.db").read_text().splitlines())
    # These families share the RAMB tile encoding. Require agreement for the
    # installed features, the missing entries, and the Spartan-7 bit mask.
    if any(installed[key] != artix[key] for key in installed.keys() & artix.keys()):
        raise ValueError(f"{filename}: Spartan-7 RAMB feature bits differ from Artix-7")
    installed_bits = {bit.lstrip("!") for encoding in installed.values() for bit in encoding.split()}
    for key in missing:
        encoding = artix[key]
        bits = {bit.lstrip("!") for bit in encoding.split()}
        if encoding != kintex[key] or any(f"bit {bit}" not in mask for bit in bits):
            raise ValueError(f"{filename}: inconsistent RAMB width bits for {key}")
        if bits & installed_bits:
            raise ValueError(f"{filename}: RAMB width bits overlap an existing feature")
        additions.setdefault(filename, []).append(f"{key} {encoding}\n")

if additions:
    shutil.copytree(spartan, destination, dirs_exist_ok=True)
    for filename, lines in additions.items():
        with (destination / filename).open("a") as output:
            output.writelines(lines)
        print(f"Added {len(lines)} RAMB36 width entries to {destination / filename}", file=sys.stderr)
    print(destination)
else:
    print(spartan)
