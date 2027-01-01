"""A content-free READY 4 test peer. Reply twice to exercise duplicate completion."""
import os
import sys


def signal(value):
    os.write(3, value.to_bytes(8, sys.byteorder))


os.write(1, b"READY 4\n")
signal(0)
for row in sys.stdin.buffer:
    fields = row.split()
    if not fields:
        continue
    if fields[0] == b"B":
        signal(0)
    elif fields[0] in (b"F", b"R"):
        value = int(fields[1])
        signal(value)
        signal(value)
        if fields[0] == b"R":
            signal(value | (1 << 63))
    elif fields[0].isdigit():
        os.write(1, fields[0] + b" 0\n")
