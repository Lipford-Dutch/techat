"""Sends `techatctl` each signal that would end it, by one shell.

usage: every_signal.py SHELL TECHATCTL SIGNAL...

SHELL is run through a link named `sh`, as a system does whose `sh` it is. From
here and not from Elixir, whose ports start a program with PIPE ignored, and a
shell cannot trap what was ignored when it started. The command makes `ready`
in TECHAT_DATA once it is at work, and `ended` when it is stopped.

Prints the signals after which the script did not end with 143, or ended before
the command. For test/techat/restore_killed_test.exs.
"""

import os
import signal
import subprocess
import sys
import tempfile
import time

shell, ctl, names = sys.argv[1], sys.argv[2], sys.argv[3:]
root = tempfile.mkdtemp()
sh = os.path.join(root, "sh")
os.symlink(shell, sh)

for name in names:
    data = tempfile.mkdtemp(dir=root)
    child = subprocess.Popen(
        [sh, ctl, "owner"], stdin=subprocess.DEVNULL, env=dict(os.environ, TECHAT_DATA=data)
    )
    until = time.time() + 10
    while not os.path.exists(os.path.join(data, "ready")):
        assert time.time() < until, "it never began"
        time.sleep(0.01)
    child.send_signal(getattr(signal, f"SIG{name}"))
    try:
        status = child.wait(9)
    except subprocess.TimeoutExpired:
        child.kill()
        status = "did not end"
    if status != 143 or not os.path.exists(os.path.join(data, "ended")):
        print(name, status)
print("tried", len(names))
