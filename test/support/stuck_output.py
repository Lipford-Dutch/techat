"""Stops a command whose output nobody reads.

usage: stuck_output.py FILE COMMAND...

Runs COMMAND with a full pipe, never read, as its standard output and error,
and an open input that gets nothing. Once FILE exists it sends SIGTERM and
prints the status the command ended with, or that it did not stop within 10
seconds. For test/techat/restore_killed_test.exs.
"""

import os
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

child = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=full, stderr=full)
end = time.time() + 30
while not os.path.exists(ready):
    assert time.time() < end, "it never began"
    time.sleep(0.05)
time.sleep(0.3)
child.terminate()
try:
    print("status", child.wait(10))
except subprocess.TimeoutExpired:
    print("status did not stop")
    child.kill()
