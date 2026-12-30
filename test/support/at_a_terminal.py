"""Stops a command that waits at a real terminal, with something half typed.

usage: at_a_terminal.py ctrl-c|term COMMAND...

Runs COMMAND on a pseudo-terminal of its own, waits until it prints "ready",
types "half-a-secret" with no Return, then presses Ctrl-C or sends SIGTERM.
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

how, command = sys.argv[1], sys.argv[2:]
main, side = pty.openpty()


def shown(until, seconds):
    seen, end = b"", time.time() + seconds
    while until not in seen and time.time() < end:
        if select.select([main], [], [], 0.1)[0]:
            seen += os.read(main, 4096)
    return seen


child = subprocess.Popen(
    command,
    stdin=side,
    stdout=side,
    stderr=side,
    start_new_session=True,
    preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0),
)
assert b"ready" in shown(b"ready", 30), "it never began"
os.write(main, b"half-a-secret")
assert b"half-a-secret" in shown(b"half-a-secret", 5), "the terminal did not take it"

if how == "ctrl-c":
    os.write(main, b"\x03")
else:
    child.send_signal(signal.SIGTERM)

try:
    status = child.wait(10)
except subprocess.TimeoutExpired:
    status = "did not stop"
    os.killpg(child.pid, signal.SIGKILL)

print("status", status)
print("shown", shown(b"never", 0.5))
mode = termios.tcgetattr(side)
print("as before", bool(mode[3] & termios.ICANON and mode[3] & termios.ECHO))
mode[3] &= ~termios.ICANON
termios.tcsetattr(side, termios.TCSANOW, mode)
print("left", os.read(side, 100) if select.select([side], [], [], 0.2)[0] else b"")
