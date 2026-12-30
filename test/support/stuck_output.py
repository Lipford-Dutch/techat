"""Stops a command whose output nobody reads.

usage: stuck_output.py FILE COMMAND...

Runs COMMAND with a full pipe, never read, as its standard output and error,
and an open input that gets nothing. Once FILE exists it sends SIGTERM and
prints the status the command ended with, or that it did not stop within 10
seconds, and how many of its processes are left a while later. It sends SIGTERM
again every quarter of a second until then. For test/techat/restore_killed_test.exs.
"""

import os
import signal
import subprocess
import sys
import time

ready, command = sys.argv[1], sys.argv[2:]
kept, full = os.pipe()
os.set_blocking(full, False)
try:
    while os.write(full, b"x"):
        pass
except BlockingIOError:
    os.set_blocking(full, True)

child = subprocess.Popen(
    command, stdin=subprocess.PIPE, stdout=full, stderr=full, start_new_session=True
)
end = time.time() + 30
while not os.path.exists(ready):
    assert time.time() < end, "it never began"
    time.sleep(0.05)
time.sleep(0.3)
end = time.time() + 10
while child.poll() is None and time.time() < end:
    child.terminate()
    time.sleep(0.25)
print("status", "did not stop" if child.poll() is None else child.returncode)
# A process that waits for this time is let go of by now.
time.sleep(2)
groups = subprocess.run(["ps", "-A", "-o", "pgid="], capture_output=True, text=True).stdout
print("left", groups.split().count(str(child.pid)))
try:
    os.killpg(child.pid, signal.SIGKILL)
except (ProcessLookupError, PermissionError):
    pass
