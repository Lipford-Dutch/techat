"""Gives the number of a session that is over to another one.

usage: given_again.py

A real number comes back only after millions of processes. So this keeps the
list that leaves_nothing.py is told, puts the number of a session that still
runs in place of the first one's, and hands it over as a helper's end does.
Prints whether that session was ended: once while the first command runs, once
after it is over. For test/techat/restore_killed_test.exs.
"""

import os
import subprocess
import sys
import time

import leaves_nothing


def ended(over):
    listed, leaves_nothing._line = os.pipe()
    first, other = (
        subprocess.Popen(command, start_new_session=True, stdin=subprocess.DEVNULL)
        for command in (["sleep", "0.3" if over else "60"], ["sleep", "60"])
    )
    leaves_nothing.end_session(first.pid)
    while leaves_nothing.running(first.pid) and over:
        time.sleep(0.02)
    os.close(leaves_nothing._line)
    told = os.fdopen(listed).read().replace(str(first.pid), str(other.pid))
    subprocess.run([sys.executable, leaves_nothing.__file__], input=told, text=True, check=True)
    was_ended = other.poll() is not None
    for command in first, other:
        command.kill()
        command.wait()
    return was_ended


print("while it runs", ended(over=False))
print("once it is over", ended(over=True))
