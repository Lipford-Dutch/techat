"""Stops a background job of an interactive shell while somebody types.

usage: background_job.py bash|zsh TECHATCTL

Runs the shell on a pseudo-terminal of its own, starts `TECHATCTL backup -`
and a `sleep` in its background, types half a line, sends SIGTERM to the
first, and types the rest. Prints, a line each: whether the job ended, whether
the line ran, and whether the other job still does. For
test/techat/restore_killed_test.exs.
"""

import os
import pty
import re
import select
import signal
import sys
import time

shell, ctl = sys.argv[1:]
plain = {"bash": ["--norc", "--noprofile", "-i"], "zsh": ["-f", "-i"]}[shell]
pid, main = pty.fork()
if pid == 0:
    os.environ["PS1"] = "$ "
    os.execvp(shell, [shell, *plain])

seen = b""


def until(pattern, seconds):
    global seen
    end = time.time() + seconds
    while not (found := re.search(pattern, seen)) and time.time() < end:
        if select.select([main], [], [], 0.1)[0]:
            try:
                seen += os.read(main, 4096)
            except OSError:
                break
    return found


def runs(job):
    try:
        os.kill(job, 0)
        return True
    except ProcessLookupError:
        return False


# What a line prints is told from its echo by the numbers.
os.write(main, b"sleep 300 & echo other=$!\n")
other = int(until(rb"other=(\d+)", 10)[1])
os.write(main, f"/bin/sh '{ctl}' backup - & echo job=$!\n".encode())
job = int(until(rb"job=(\d+)", 10)[1])
assert until(rb"ready", 10), "it never began"
time.sleep(0.5)
os.write(main, b"echo sum=$((40")
time.sleep(0.5)
os.kill(job, signal.SIGTERM)

end = time.time() + 10
while runs(job) and time.time() < end:
    until(rb"never", 0.1)
print("job ended", not runs(job))
time.sleep(0.5)
try:
    os.write(main, b" + 2))\n")
except OSError:
    pass
print("typed line ran", bool(until(rb"sum=42", 5)))
print("other job runs", runs(other))
for left in (other, job, pid):
    try:
        os.kill(left, signal.SIGKILL)
    except ProcessLookupError:
        pass
