"""Ends what a helper started, however the helper itself ends.

A helper that gives its command a session of its own calls `end_session(id)`
with that session's id. The test ends the helper's own group, which that session
is not in. So another process waits for the helper's end, a KILL included, and
then ends every process of those sessions.

Once a command is collected and nothing of its session runs, the system may give
that number to somebody else. So a helper collects its command only after
`running(id)` has found nothing left. For the scripts beside this one.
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


def running(session):
    """The processes of the session that run. With none, it is off the list."""
    left = [*_members({session})]
    if not left:
        os.write(_line, f"-{session}\n".encode())
    return left


def _members(sessions):
    listed = subprocess.run(["ps", "-A", "-o", "pid=,stat="], capture_output=True, text=True)
    for pid, stat in (line.split()[:2] for line in listed.stdout.splitlines()):
        pid = int(pid)
        try:
            # The leader counts by its number: it may not have begun the session yet.
            if not stat.startswith("Z") and (pid in sessions or os.getsid(pid) in sessions):
                yield pid
        except OSError:
            pass


def _wait_and_end():
    sessions = set()
    for line in os.fdopen(0):
        # A number with a minus is a session that is over.
        (sessions.discard if line[0] == "-" else sessions.add)(abs(int(line)))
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
