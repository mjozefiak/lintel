"""Peak memory of a local model server, sampled while `run.py --server-pid` calls it (macOS only).

Two numbers, because the weights are a memory-mapped file: `rss` (resident pages, the mapped weights included once
they are touched) and `footprint` (`phys_footprint`, what Activity Monitor calls Memory: buffers and the KV cache,
without clean mapped file pages). `footprint_peak` is the kernel's own lifetime maximum, so sampling cannot miss it.
"""

import ctypes
import threading

RUSAGE_INFO_V4 = 4


class RUsageInfoV4(ctypes.Structure):
    """`struct rusage_info_v4` of <sys/resource.h>."""
    _fields_ = [("ri_uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        "ri_user_time", "ri_system_time", "ri_pkg_idle_wkups", "ri_interrupt_wkups", "ri_pageins", "ri_wired_size",
        "ri_resident_size", "ri_phys_footprint", "ri_proc_start_abstime", "ri_proc_exit_abstime",
        "ri_child_user_time", "ri_child_system_time", "ri_child_pkg_idle_wkups", "ri_child_interrupt_wkups",
        "ri_child_pageins", "ri_child_elapsed_abstime", "ri_diskio_bytesread", "ri_diskio_byteswritten",
        "ri_cpu_time_qos_default", "ri_cpu_time_qos_maintenance", "ri_cpu_time_qos_background",
        "ri_cpu_time_qos_utility", "ri_cpu_time_qos_legacy", "ri_cpu_time_qos_user_initiated",
        "ri_cpu_time_qos_user_interactive", "ri_billed_system_time", "ri_serviced_system_time",
        "ri_logical_writes", "ri_lifetime_max_phys_footprint", "ri_instructions", "ri_cycles", "ri_billed_energy",
        "ri_serviced_energy", "ri_interval_max_phys_footprint", "ri_runnable_time")]


def usage(pid):
    """Memory of process `pid` now, in bytes; raises `OSError` when it cannot be read."""
    info = RUsageInfoV4()
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    if libproc.proc_pid_rusage(int(pid), RUSAGE_INFO_V4, ctypes.byref(info)) != 0:
        raise OSError(ctypes.get_errno(), "proc_pid_rusage(%s)" % pid)
    return {"rss": info.ri_resident_size, "footprint_peak": info.ri_lifetime_max_phys_footprint}


def peak(a, b):
    """The larger value per key of two samples (either may be empty or `None`)."""
    a, b = a or {}, b or {}
    return dict((k, max(a.get(k, 0), b.get(k, 0))) for k in sorted(set(a) | set(b)))


class Sampler:
    """Keeps the peak of `read()` while the `with` block runs. A failed read in the block ends the sampling."""

    def __init__(self, read, interval=1.0):
        self.read, self.interval, self.value = read, interval, {}
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._loop, daemon=True)

    def _loop(self):
        while not self._stop.wait(self.interval):
            try:
                self.value = peak(self.value, self.read())
            except OSError:
                return

    def __enter__(self):
        self.value = self.read()
        self._thread.start()
        return self

    def __exit__(self, *_):
        self._stop.set()
        self._thread.join()
        try:
            self.value = peak(self.value, self.read())
        except OSError:
            pass
        return False
