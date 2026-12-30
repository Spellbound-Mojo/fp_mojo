"""POSIX measurements used by scheduler tests and benchmarks."""

from std.ffi import c_int, external_call
from std.os import abort
from std.sys.info import CompilationTarget, platform_map
from fp._internal.os import (
    OSError, _fcntl, F_GETFD, F_GETFL, FD_CLOEXEC, O_NONBLOCK, _read_clock,
    _nanoseconds_per_second, threads_supported,
)


def is_nonblocking(fd: c_int) raises OSError -> Bool:
    """Report whether O_NONBLOCK is set in a descriptor's status flags.

    Args:
        fd: An open descriptor.

    Returns:
        True when reads and writes fail with EAGAIN instead of blocking.

    Raises:
        OSError: From fcntl(F_GETFL), such as EBADF.
    """
    return (_fcntl(fd, F_GETFL, 0) & O_NONBLOCK) != 0


def is_close_on_exec(fd: c_int) raises OSError -> Bool:
    """Report whether FD_CLOEXEC is set in a descriptor's flags.

    Args:
        fd: An open descriptor.

    Returns:
        True when exec closes the descriptor.

    Raises:
        OSError: From fcntl(F_GETFD), such as EBADF.
    """
    return (_fcntl(fd, F_GETFD, 0) & FD_CLOEXEC) != 0


comptime CLOCK_THREAD_CPUTIME_ID: c_int = c_int(platform_map[T=Int, "CLOCK_THREAD_CPUTIME_ID", linux=3, macos=16]())


def thread_cpu_nanoseconds() -> Int:
    """Read the calling thread's CPU time, user and system together.

    Returns:
        Nanoseconds of CPU time the calling thread has used.
    """
    return _read_clock[CLOCK_THREAD_CPUTIME_ID]()


# ===------------------------------------------------------------------=== #
# CPU time
# ===------------------------------------------------------------------=== #

comptime RUSAGE_SELF: c_int = 0


@fieldwise_init
struct CpuTime(Copyable, TrivialRegisterPassable):
    """User and system CPU time from getrusage, in nanoseconds."""

    var user_nanoseconds: Int
    """Time spent executing user code."""
    var system_nanoseconds: Int
    """Time spent in the kernel on the caller's behalf."""

    def total_nanoseconds(self) -> Int:
        """Add user and system time.

        Returns:
            The total CPU time.
        """
        return self.user_nanoseconds + self.system_nanoseconds


def _timeval_nanoseconds(usage: Array[Int64, 18], index: Int) -> Int:
    # struct timeval is 16 bytes: time_t tv_sec at 0, then tv_usec at 8, a long
    # on Linux and a 32-bit suseconds_t followed by padding on macOS (both
    # verified; read as the low half on little-endian targets).
    var microseconds = Int(usage[index + 1])
    comptime if CompilationTarget.is_macos():
        microseconds = Int(Int32(usage[index + 1] & 0xFFFFFFFF))
    return Int(usage[index]) * _nanoseconds_per_second + microseconds * 1000


def getrusage(who: c_int) raises OSError -> CpuTime:
    """Read the CPU time used by the process or the calling thread.

    `struct rusage` is 144 bytes on 64-bit Linux and macOS (both
    verified): ru_utime at 0 and ru_stime at 16, then fourteen longs that
    this wrapper does not report.

    Args:
        who: RUSAGE_SELF for the whole process. The calling thread's time is
            `thread_cpu_nanoseconds()`.

    Returns:
        The user and system CPU time.

    Raises:
        OSError: EINVAL for an unsupported `who`.
    """
    var usage = Array[Int64, 18](fill=0)
    if external_call["getrusage", c_int](who, usage.unsafe_ptr()) != 0:
        raise OSError.last("getrusage")
    return CpuTime(_timeval_nanoseconds(usage, 0), _timeval_nanoseconds(usage, 2))


# ===------------------------------------------------------------------=== #
# Process
# ===------------------------------------------------------------------=== #

comptime _PROC_PIDTASKINFO: c_int = 4
"""macOS's proc_pidinfo flavor for `struct proc_taskinfo` (verified)."""


def _task_info() -> Array[Int64, 12]:
    # struct proc_taskinfo is 96 bytes on macOS (verified): the uint64
    # pti_resident_size at 8, and the int32 pti_threadnum at 84, the high half
    # of word 10 on little-endian targets.
    var info = Array[Int64, 12](fill=0)
    if external_call["proc_pidinfo", c_int](external_call["getpid", c_int](), _PROC_PIDTASKINFO, UInt64(0), info.unsafe_ptr(), c_int(96)) != 96:
        abort("fp._internal.os: proc_pidinfo failed")
    return info^


def process_thread_count() -> Int:
    """Count the calling process's threads.

    From the `Threads` line of /proc/self/status on Linux and from
    proc_pidinfo on macOS. A thread joined a moment ago may still be counted.

    Returns:
        The number of threads in the process.
    """
    comptime if CompilationTarget.is_macos():
        return Int(Int32(_task_info()[10] >> 32))
    else:
        try:
            with open("/proc/self/status", "r") as file:
                for line in file.read().split("\n"):
                    if line.startswith("Threads:"):
                        return Int(String(line[byte=8:].strip()))
        except:
            pass
        abort("fp._internal.os: cannot read Threads from /proc/self/status")


def process_resident_bytes() -> Int:
    """Measure the calling process's resident set.

    From the second field of /proc/self/statm, in pages, on Linux and from
    proc_pidinfo on macOS.

    Returns:
        The resident set in bytes.
    """
    comptime if CompilationTarget.is_macos():
        return Int(_task_info()[1])
    else:
        try:
            with open("/proc/self/statm", "r") as file:
                return Int(file.read().split(" ")[1]) * Int(external_call["getpagesize", c_int]())
        except:
            pass
        abort("fp._internal.os: cannot read /proc/self/statm")


def current_thread_stack_bytes() -> Int:
    """The calling thread's native stack size.

    From pthread_getattr_np on Linux, where glibc reports the current
    `RLIMIT_STACK` for the main thread, and pthread_get_stacksize_np on macOS.
    """
    comptime assert threads_supported, "OS threads are qualified only on 64-bit Linux and macOS"
    comptime if CompilationTarget.is_macos():
        return Int(external_call["pthread_get_stacksize_np", UInt](external_call["pthread_self", UInt64]()))
    else:
        var attributes = Array[UInt64, 8](fill=0)
        if external_call["pthread_getattr_np", c_int](external_call["pthread_self", UInt64](), Pointer(to=attributes)) != 0:
            abort("fp._internal.os: pthread_getattr_np failed")
        var size = UInt(0)
        var status = external_call["pthread_attr_getstacksize", c_int](Pointer(to=attributes), Pointer(to=size))
        _ = external_call["pthread_attr_destroy", c_int](Pointer(to=attributes))
        if status != 0:
            abort("fp._internal.os: pthread_attr_getstacksize failed")
        return Int(size)
