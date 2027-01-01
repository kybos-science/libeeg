"""ctypes declarations for the libeeg driver ABI (include/eeg.h)."""
import ctypes as c
import os
from pathlib import Path
import sys

U, N, T, P = c.c_uint32, c.c_size_t, c.c_uint64, c.c_void_p


class Message(c.Structure):
    _fields_ = [("epoch", T), ("ordinal", T), ("arrival_ns", T),
                ("source", U), ("bytes", c.c_char_p), ("len", N)]


class Event(c.Structure):
    _fields_ = [("message", c.POINTER(Message)), ("counts", c.POINTER(c.c_int32)),
                ("offset", N), ("length", N), ("kind", U), ("sequence", U),
                ("tag", U), ("channels", U), ("frames", U), ("packet_offset", N),
                ("reason", U), ("flags", U)]


Emit = c.CFUNCTYPE(None, P, c.POINTER(Event))
Decode = c.CFUNCTYPE(c.c_int, c.POINTER(Message), Emit, P)
Command = c.CFUNCTYPE(c.c_int, U, P, N, c.POINTER(U))


class Driver(c.Structure):
    _fields_ = [("version", U), ("hz", U), ("decode", Decode), ("command", Command)]


def load_library(path=None):
    """Load an explicit shared library, LIBEEG_LIBRARY or this checkout's build."""
    path = path or os.getenv("LIBEEG_LIBRARY")
    if not path:
        root = Path(__file__).resolve().parents[2] / "zig-out"
        path = root / {"darwin": "lib/libeeg.dylib", "win32": "bin/eeg.dll"}.get(
            sys.platform, "lib/libeeg.so")
    lib = c.CDLL(os.fspath(path))
    lib.eeg_athena.argtypes = []
    lib.eeg_athena.restype = c.POINTER(Driver)
    return lib


def load(path=None):
    """Return the Muse S Athena driver while keeping the shared object alive."""
    lib = load_library(path)
    driver = lib.eeg_athena().contents
    if driver.version != 2:
        raise RuntimeError("Unexpected driver ABI")
    driver._library = lib
    return driver
