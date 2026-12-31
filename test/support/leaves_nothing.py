"""Ends what a helper started, however the helper itself ends.

A helper that gives its command a session of its own calls `end_session(id)`
with that session's id. The test ends the helper's own group, which that session
is not in. So another process waits for the helper's end, a KILL included, and
then ends every process of those sessions. For the scripts beside this one.
"""

import os
import signal
import subprocess
import sys
import time

_line = None


def end_session(session):
    global _line
    if _line is None:
        # Only the helper holds the writing end, so its end is the end of input.
        reading, _line = os.pipe()
        subprocess.Popen(
            [sys.executable, __file__],
            stdin=reading,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        os.close(reading)
    os.write(_line, f"{session}\n".encode())


def _members(sessions):
    listed = subprocess.run(["ps", "-A", "-o", "pid=,stat="], capture_output=True, text=True)
    for pid, stat in (line.split()[:2] for line in listed.stdout.splitlines()):
        try:
            if not stat.startswith("Z") and os.getsid(int(pid)) in sessions:
                yield int(pid)
        except OSError:
            pass


def _wait_and_end():
    sessions = {int(line) for line in os.fdopen(0)}
    until = time.time() + 10
    # Again, for what one of them started just before it ended.
    while (left := [*_members(sessions)]) and time.time() < until:
        for pid in left:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        time.sleep(0.05)


if __name__ == "__main__":
    _wait_and_end()
