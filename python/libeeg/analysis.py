"""Owned Python copies of the native analysis API 1 callbacks."""
import ctypes as c
from .native import Driver, Message, U, N, T, P

QUALITY = ("clean", "rail", "step", "flat", "excess_power", "contact", "malformed",
           "counter_gap", "arrival_gap", "stale", "late", "epoch_change",
           "layout_change", "missing_slot", "reordered", "motion")
LABELS = ("rms", "delta", "theta", "alpha", "beta", "gamma")
D = c.c_double


class Config(c.Structure):
    _fields_ = [
        ("rate", U), ("slot", U), ("window", U), ("baseline_windows", U),
        ("low", c.c_int32), ("high", c.c_int32), ("max_step", D),
        ("min_rms", D), ("max_rms", D), ("stale_ns", T), ("counter_modulus", U),
    ]


class Reference(c.Structure):
    _fields_ = [("epoch", T), ("ordinal", T), ("offset", N), ("index", U)]

    def fields(self):
        return {key: getattr(self, key) for key, _ in self._fields_}


class Features(c.Structure):
    _fields_ = [
        ("quality", U), ("spectral", U), ("baseline_count", U), ("normalized", U),
        ("first", Reference), ("last", Reference), ("values", D * 6),
        ("mean", D * 6), ("deviation", D * 6), ("z", D * 6),
        ("recent_count", U), ("recent_mean", D * 6), ("recent_deviation", D * 6),
    ]


FeatureCallback = c.CFUNCTYPE(None, P, c.POINTER(Features))


class Analyzer:
    """One serialized Athena slot. Close before unloading the driver."""

    def __init__(self, driver, slot=0):
        self.driver = driver
        self.lib = lib = driver._library
        if lib.eeg_analysis_version() != 1:
            raise RuntimeError("Expected libeeg analysis API 1")
        for name, result, args in (
            ("eeg_athena_config", Config, [U]),
            ("eeg_analyzer_open", P, [c.POINTER(Config)]),
            ("eeg_analyzer_close", None, [P]),
            ("eeg_analyzer_tick", c.c_int, [P, T]),
            ("eeg_analyzer_feed", c.c_int, [P, c.POINTER(Driver), c.POINTER(Message),
                                          T, c.c_int, FeatureCallback, P]),
        ):
            fn = getattr(lib, name)
            fn.restype, fn.argtypes = result, args
        if slot not in range(8):
            raise ValueError("Invalid Athena slot")
        cfg = lib.eeg_athena_config(slot)
        self.ptr = lib.eeg_analyzer_open(c.byref(cfg))
        if not self.ptr:
            raise ValueError("Failed to open analyzer")

    def feed(self, message, now_ns):
        if not self.ptr:
            raise RuntimeError("Closed analyzer")
        result = []

        @FeatureCallback
        def copy(_, ptr):
            result.append(Features.from_buffer_copy(ptr.contents))

        if self.lib.eeg_analyzer_feed(self.ptr, c.byref(self.driver), c.byref(message),
                                      now_ns, 1, copy, None) != 0:
            raise ValueError("Native analysis failed")
        return result

    def stale(self, now_ns):
        return self.lib.eeg_analyzer_tick(self.ptr, now_ns) == 1

    def close(self):
        if self.ptr:
            self.lib.eeg_analyzer_close(self.ptr)
            self.ptr = None
