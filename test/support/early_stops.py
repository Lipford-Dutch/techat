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


def end(child):
    """Ends the script and what it started, whatever they do with a stop."""
    if child.poll() is None:
        subprocess.run(["pkill", "-KILL", "-P", str(child.pid)])
        child.kill()
        child.wait()


def stop(sh, began):
    """Whether one stop came before the command had started."""
    child = subprocess.Popen(
        [sh, ctl, "migrate"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        env=dict(os.environ, BEGAN=began),
    )
    try:
        time.sleep(random.uniform(0, 0.006))
        child.terminate()
        said = child.communicate(timeout=20)[0].decode()
    except subprocess.TimeoutExpired:
        sys.exit("a command had not ended 20 seconds after its stop")
    finally:
        end(child)
    if child.returncode == -signal.SIGTERM:
        return False
    if child.returncode != 143:
        print("status", child.returncode, said)
    return not os.path.exists(began)


with tempfile.TemporaryDirectory() as root:
    sh = os.path.join(root, "sh")
    os.symlink(shell, sh)
    early = sum(stop(sh, os.path.join(root, str(n))) for n in range(times))

print("some came before the start" if early else "no stop came before the command had started")
