"""Runs `techatctl` with its input or outputs closed, by one shell.

usage: closed_ends.py SHELL TECHATCTL

SHELL is run through a link named `sh`, as a system does whose `sh` it is. For
each of the three closed, and all of them at once, it runs `TECHATCTL owner`
to its end, once well and once not, and stops it with SIGTERM once it is at
work. Prints the statuses, and how many commands were still at work when the
script had ended. For test/techat/restore_killed_test.exs, whose command
touches `ready` in TECHAT_DATA.
"""

import os
import signal
import subprocess
import sys
import tempfile
import time

from leaves_nothing import end_session, running

shell, ctl = sys.argv[1:]
root = tempfile.mkdtemp()
sh = os.path.join(root, "sh")
os.symlink(shell, sh)


def run(fds, ends="", stop=False):
    data = tempfile.mkdtemp(dir=root)
    # What `ends` holds is also one more round of the command's loop.
    env = dict(os.environ, TECHAT_DATA=data, ENDS="x " * 600 if stop else ends)
    child = subprocess.Popen(
        [sh, ctl, "owner"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        env=env,
        start_new_session=True,
        preexec_fn=lambda: [os.close(fd) for fd in fds],
    )
    end_session(child.pid)
    if stop:
        until = time.time() + 10
        while not os.path.exists(os.path.join(data, "ready")) and time.time() < until:
            time.sleep(0.01)
        # `child.terminate()` would collect it, see leaves_nothing.py.
        os.kill(child.pid, signal.SIGTERM)
    until = time.time() + 20
    while child.pid in running(child.pid) and time.time() < until:
        time.sleep(0.02)
    # The script is the group's leader; what it started is in its group.
    listed = subprocess.run(["ps", "-A", "-o", "pgid=,args="], capture_output=True, text=True)
    lines = [line.split(None, 1) for line in listed.stdout.splitlines()]
    behind = any(len(l) == 2 and l[0] == str(child.pid) and "bin/techat " in l[1] for l in lines)
    # What the script leaves for a moment is over too before it is collected.
    while (left := running(child.pid)) and time.time() < until:
        time.sleep(0.02)
    return "did not end" if child.pid in left else child.wait(), behind


for fds in (0,), (1,), (2,), (0, 1, 2):
    done, failed, stopped = run(fds), run(fds, ends="3"), run(fds, stop=True)
    behind = sum(r[1] for r in (done, failed, stopped))
    print(
        f"closed {' '.join(map(str, fds))}: done {done[0]}, failed {failed[0]},"
        f" stopped {stopped[0]}, left behind {behind}"
    )
