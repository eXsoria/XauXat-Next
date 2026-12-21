"""Optional test fixture only. One ephemeral key, synthetic input via local pipes."""
import os
import struct
import sys

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


def read_exact(size):
    if size > 2 * 1024 * 1024:
        raise ValueError("invalid fixture size")
    data = sys.stdin.buffer.read(size)
    if len(data) != size:
        raise EOFError
    return data


def run():
    cipher = AESGCM(AESGCM.generate_key(bit_length=256))
    while mode := sys.stdin.buffer.read(1):
        context_len, input_len = struct.unpack("<II", read_exact(8))
        context = read_exact(context_len)
        data = read_exact(input_len)
        if mode == b"S":
            nonce = os.urandom(12)
            result = nonce + cipher.encrypt(nonce, data, context)
        elif mode == b"O":
            try:
                result = cipher.decrypt(data[:12], data[12:], context)
            except (InvalidTag, ValueError):
                result = b""
        else:
            raise ValueError("invalid test command")
        sys.stdout.buffer.write(struct.pack("<I", len(result)) + result)
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    run()
