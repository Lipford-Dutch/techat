"""Stops a command that waits at a real terminal, with something half typed.

usage: at_a_terminal.py ctrl-c|term COMMAND...

Runs COMMAND on a pseudo-terminal of its own, waits until it prints "ready",
types "half-a-secret" with no Return, then presses Ctrl-C or sends SIGTERM.
This script leads the terminal's session, as a shell does: on macOS the
terminal is gone once its leader ends, and a leader's end waits until what it
wrote was read.

Prints, a line each: the status it ended with, what the terminal showed after
that, and what is left in the terminal for a shell to read. For
test/techat/restore_killed_test.exs.
"""

import fcntl
import os
import pty
import select
import signal
import subprocess
import sys
import termios
import time

from leaves_nothing import end_session, running

how, command = sys.argv[1], sys.argv[2:]

# A process that leads its group already cannot begin a session.
if pid := os.fork():
    end_session(pid)
    while pid in running(pid):
        time.sleep(0.05)
    sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) and 1)
os.setsid()
main, side = pty.openpty()
fcntl.ioctl(side, termios.TIOCSCTTY, 0)
# Ctrl-C reaches this script too. Ignored, it would be ignored in COMMAND.
signal.signal(signal.SIGINT, lambda *_: None)


def shown(until, seconds):
    seen, end = b"", time.time() + seconds
    while until not in seen and time.time() < end:
        if select.select([main], [], [], 0.1)[0]:
            seen += os.read(main, 4096)
    return seen


child = subprocess.Popen(command, stdin=side, stdout=side, stderr=side)
assert b"ready" in shown(b"ready", 30), "it never began"
os.write(main, b"half-a-secret")
assert b"half-a-secret" in shown(b"half-a-secret", 5), "the terminal did not take it"

if how == "ctrl-c":
    os.write(main, b"\x03")
else:
    child.send_signal(signal.SIGTERM)

seen, end = b"", time.time() + 10
while (status := child.poll()) is None and time.time() < end:
    seen += shown(b"never", 0.1)
if status is None:
    status = "did not stop"
    child.kill()

print("status", status)
print("shown", seen + shown(b"never", 0.5))
mode = termios.tcgetattr(side)
print("as before", bool(mode[3] & termios.ICANON and mode[3] & termios.ECHO))
mode[3] &= ~termios.ICANON
termios.tcsetattr(side, termios.TCSANOW, mode)
print("left", os.read(side, 100) if select.select([side], [], [], 0.2)[0] else b"")
