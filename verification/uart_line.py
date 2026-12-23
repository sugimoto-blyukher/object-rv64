import argparse
import random
import time

import serial

parser = argparse.ArgumentParser()
parser.add_argument("port")
parser.add_argument("--baud", type=int, default=1000000)
args = parser.parse_args()
with serial.Serial(args.port, args.baud, timeout=0.25, exclusive=True) as port:
    port.reset_input_buffer()
    rng = random.Random(0xA750)
    data = bytes(range(256)) + rng.randbytes(768)
    begin = time.monotonic()
    for index, byte in enumerate(data):
        port.write(bytes([byte]))
        answer = port.read(1)
        if answer != bytes([byte]):
            raise SystemExit(f"UART failure at byte {index}: sent {byte:#x}, received {answer.hex() or 'nothing'}")
    print(f"PASS {len(data)} paced UART 8N1 byte round trips at {args.baud} baud in {time.monotonic() - begin:.3f} s")
