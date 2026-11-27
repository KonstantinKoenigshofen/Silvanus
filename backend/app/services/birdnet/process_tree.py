"""Contain BirdNET's own subprocesses as well as its supervising process."""
import ctypes
from ctypes import wintypes
import os
import signal


# Fasst den Inferenzprozess und seine Kindprozesse in einem Windows-Jobobjekt zusammen.
class WindowsJob:
    """Closing the non-inheritable job handle kills all assigned descendants.

    See https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects
    The worker must not receive work until assignment has succeeded.
    """

    # Ordnet den gestarteten Prozess einem Windows-Job zu, der auch seine Kindprozesse erfasst.
    def __init__(self, process):
        # Über ctypes übergibt Python diese Strukturen an Windows. Das Job-Objekt fasst
        # den BirdNET-Prozess und seine Kindprozesse für einen gemeinsamen Abbruch zusammen.
        class BasicLimits(ctypes.Structure):
            _fields_ = [
                ("PerProcessUserTimeLimit", ctypes.c_int64),
                ("PerJobUserTimeLimit", ctypes.c_int64),
                ("LimitFlags", wintypes.DWORD),
                ("MinimumWorkingSetSize", ctypes.c_size_t),
                ("MaximumWorkingSetSize", ctypes.c_size_t),
                ("ActiveProcessLimit", wintypes.DWORD),
                ("Affinity", ctypes.c_size_t),
                ("PriorityClass", wintypes.DWORD),
                ("SchedulingClass", wintypes.DWORD),
            ]

        # Windows-Struktur für erweiterte Job-Limits, einschließlich des Abbruchflags.
        class ExtendedLimits(ctypes.Structure):
            _fields_ = [
                ("BasicLimitInformation", BasicLimits),
                ("IoInfo", ctypes.c_uint64 * 6),
                ("ProcessMemoryLimit", ctypes.c_size_t),
                ("JobMemoryLimit", ctypes.c_size_t),
                ("PeakProcessMemoryUsed", ctypes.c_size_t),
                ("PeakJobMemoryUsed", ctypes.c_size_t),
            ]

        self._api = ctypes.WinDLL("kernel32", use_last_error=True)
        self._api.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
        self._api.CreateJobObjectW.restype = wintypes.HANDLE
        self._api.SetInformationJobObject.argtypes = [
            wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD,
        ]
        self._api.SetInformationJobObject.restype = wintypes.BOOL
        self._api.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
        self._api.AssignProcessToJobObject.restype = wintypes.BOOL
        self._api.CloseHandle.argtypes = [wintypes.HANDLE]
        self._api.CloseHandle.restype = wintypes.BOOL
        self._handle = self._api.CreateJobObjectW(None, None)
        if not self._handle:
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            limits = ExtendedLimits()
            limits.BasicLimitInformation.LimitFlags = 0x2000  # KILL_ON_JOB_CLOSE
            if not self._api.SetInformationJobObject(
                self._handle, 9, ctypes.byref(limits), ctypes.sizeof(limits),
            ):
                raise ctypes.WinError(ctypes.get_last_error())
            # On Windows multiprocessing exposes the owned process handle here.
            if not self._api.AssignProcessToJobObject(self._handle, process.sentinel):
                raise ctypes.WinError(ctypes.get_last_error())
        except BaseException:
            self.close()
            raise

    # Schließt das Windows-Job-Handle und beendet damit die zugeordneten Prozesse.
    def close(self):
        if self._handle is not None:
            if not self._api.CloseHandle(self._handle):
                raise ctypes.WinError(ctypes.get_last_error())
            self._handle = None


# Beendet den Analyseprozess samt Nachkommen und wartet auf sein Ende.
def terminate_process_tree(process, job: WindowsJob | None) -> None:
    # Windows beendet die zugeordnete Prozessgruppe beim Schließen des Job-Handles.
    # Auf POSIX-Systemen kann die von _serve angelegte Prozessgruppe ein Signal empfangen.
    if job is not None:
        job.close()
    elif os.name != "nt":
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            # The spawned process may not have entered setsid() yet.
            if process.is_alive():
                process.kill()
    elif process.is_alive():
        # Job assignment failed before the worker received any work.
        process.kill()
    process.join(timeout=2)
    if process.is_alive():
        process.kill()
        process.join(timeout=2)
    if process.is_alive():
        raise RuntimeError("Analyseprozess konnte nicht beendet werden")
    process.close()
