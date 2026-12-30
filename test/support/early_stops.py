"""Stops `techatctl` in its first milliseconds, many times, run by one shell.

usage: early_stops.py SHELL TECHATCTL TIMES

SHELL is run through a link named `sh`, as a system does whose `sh` it is. The
command makes the file named by BEGAN when it starts.

Prints every status but 143, with what was said, and then whether any stop
came before the command had started, which is what this is for. A signal from
before the script has its trap ends the shell itself, which is right, and
counts for nothing. For test/techat/restore_killed_test.exs.
"""

import os
import random
import signal
import subprocess
import sys
import tempfile
import time

shell, ctl, times = sys.argv[1], sys.argv[2], int(sys.argv[3])
root = tempfile.mkdtemp()
sh = os.path.join(root, "sh")
os.symlink(shell, sh)
early = 0

for n in range(times):
    began = os.path.join(root, str(n))
    child = subprocess.Popen(
        [sh, ctl, "migrate"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        env=dict(os.environ, BEGAN=began),
    )
    time.sleep(random.uniform(0, 0.006))
    child.terminate()
    said = child.communicate(timeout=20)[0].decode()
    if child.returncode == -signal.SIGTERM:
        continue
    if child.returncode != 143:
        print("status", child.returncode, said)
    early += not os.path.exists(began)

print("some came before the start" if early else "no stop came before the command had started")
