"""Independent test adapter for the NaCl box precomputation used by SMP."""
import ctypes
import ctypes.util
from functools import lru_cache
import os

from nacl.secret import SecretBox


@lru_cache(maxsize=1)
def sodium():
    path = os.environ.get("SODIUM_LIBRARY") or ctypes.util.find_library("sodium")
    if not path:
        raise RuntimeError("Install libsodium or set SODIUM_LIBRARY to its full path")
    library = ctypes.CDLL(path)
    if library.sodium_init() < 0:
        raise RuntimeError("libsodium unavailable")
    library.crypto_core_hsalsa20.argtypes = [ctypes.c_void_p] * 4
    library.crypto_core_hsalsa20.restype = ctypes.c_int
    return library


def smp_box(key):
    if len(key) != 32:
        raise ValueError("SMP expects a 32-byte key")
    output = ctypes.create_string_buffer(32)
    if sodium().crypto_core_hsalsa20(output, bytes(16), key, None) != 0:
        raise RuntimeError("libsodium precomputation failed")
    return SecretBox(output.raw)
