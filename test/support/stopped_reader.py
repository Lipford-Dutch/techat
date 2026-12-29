"""A real SQLite reader that stops as it gets in to read a file.

usage: stopped_reader.py FILE

SQLite takes a shared lock on one byte of the file for an instant while it
gets its read lock (`unixLock` in sqlite3.c). SQLite lets its system calls be
replaced (`xSetSystemCall`), so this one stops inside its `SELECT` right after
that lock and prints "in". A line on standard input lets the `SELECT` go on,
and it prints "read" and SQLite's result. The next line, or the end of the
input, ends it. For test/techat/file_lock_test.exs.

The SQLite is the one Python was built with; the lock is part of SQLite's file
format, the same in every version.
"""

import _sqlite3
import ctypes as c
import fcntl
import os
import platform
import sys

PENDING_BYTE = 0x40000000
# In <sqlite3.h>: numbers and pointers up to xSetSystemCall.
HEAD = [("iVersion", c.c_int), ("szOsFile", c.c_int), ("mxPathname", c.c_int),
        ("pNext", c.c_void_p), ("zName", c.c_char_p), ("pAppData", c.c_void_p)]
CALLS = ["Open", "Delete", "Access", "FullPathname", "DlOpen", "DlError", "DlSym", "DlClose",
         "Randomness", "Sleep", "CurrentTime", "GetLastError", "CurrentTimeInt64"]
SetSystemCall = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_char_p, c.c_void_p)


class Vfs(c.Structure):
    _fields_ = HEAD + [(name, c.c_void_p) for name in CALLS] + [("SetSystemCall", SetSystemCall)]


# struct flock, which is laid out differently on macOS.
class Flock(c.Structure):
    _fields_ = (
        [("start", c.c_int64), ("len", c.c_int64), ("pid", c.c_int), ("type", c.c_short),
         ("whence", c.c_short)]
        if sys.platform == "darwin"
        else [("type", c.c_short), ("whence", c.c_short), ("start", c.c_int64),
              ("len", c.c_int64), ("pid", c.c_int)]
    )


real = c.CDLL(None, use_errno=True).fcntl
real.argtypes = [c.c_int, c.c_int]
real.restype = c.c_int
stopped = False


def call(fd, cmd, arg):
    global stopped
    result = real(fd, cmd, c.c_void_p(arg))
    if cmd == fcntl.F_SETLK and result == 0 and not stopped:
        lock = Flock.from_address(arg)
        if lock.type == fcntl.F_RDLCK and lock.start == PENDING_BYTE:
            stopped = True
            print("in", flush=True)
            if not sys.stdin.readline():
                os._exit(0)
    return result


# The third argument is variadic: on Apple silicon it is on the stack, after
# the eight registers.
if sys.platform == "darwin" and platform.machine() == "arm64":
    hook = c.CFUNCTYPE(c.c_int, c.c_int, c.c_int, *[c.c_void_p] * 7, use_errno=True)(
        lambda fd, cmd, *rest: call(fd, cmd, rest[-1])
    )
else:
    hook = c.CFUNCTYPE(c.c_int, c.c_int, c.c_int, c.c_void_p, use_errno=True)(call)

sql = c.CDLL(_sqlite3.__file__)
sql.sqlite3_vfs_find.restype = c.POINTER(Vfs)
sql.sqlite3_vfs_find.argtypes = [c.c_char_p]
sql.sqlite3_initialize()
vfs = sql.sqlite3_vfs_find(None)
assert vfs.contents.SetSystemCall(vfs, b"fcntl", c.cast(hook, c.c_void_p)) == 0

db = c.c_void_p()
sql.sqlite3_open.argtypes = [c.c_char_p, c.c_void_p]
sql.sqlite3_exec.argtypes = [c.c_void_p, c.c_char_p, c.c_void_p, c.c_void_p, c.c_void_p]
assert sql.sqlite3_open(sys.argv[1].encode(), c.byref(db)) == 0
result = sql.sqlite3_exec(db, b"SELECT count(*) FROM sqlite_master", None, None, None)
print("read", result, flush=True)
sys.stdin.readline()
