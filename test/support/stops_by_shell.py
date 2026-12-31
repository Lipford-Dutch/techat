"""Stops `techatctl` many times over, run by one shell.

usage: stops_by_shell.py SHELL TECHATCTL TIMES

SHELL is run through a link named `sh`, as a system does whose `sh` it is.
A few at a time, and TIMES of each, it stops `TECHATCTL owner`:

- quiet: with its output read. The command says nothing, so nobody should.
- unread: with a full pipe as its output, which nobody reads.
- last word: the same, and the command ignores the signal, so the script ends
  it and has something to say. Only a few of these: each takes 5 seconds.

Prints, a line each, how many did not end as they should: with 143, in time,
and with no other output. For test/techat/restore_killed_test.exs.
"""

import os
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

shell, ctl, times = sys.argv[1], sys.argv[2], int(sys.argv[3])
root = tempfile.mkdtemp()
sh = os.path.join(root, "sh")
os.symlink(shell, sh)


def full_pipe():
    kept, full = os.pipe()
    os.set_blocking(full, False)
    # By the page first: a byte at a time took most of the whole test's time.
    for some in b"x" * 4096, b"x":
        try:
            while os.write(full, some):
                pass
        except BlockingIOError:
            pass
    os.set_blocking(full, True)
    return kept, full


def stop(unread, ignores, seconds):
    data = tempfile.mkdtemp(dir=root)
    env = dict(os.environ, TECHAT_DATA=data)
    if ignores:
        env["IGNORES"] = "yes"
    ends = full_pipe() if unread else (None, subprocess.PIPE)
    child = subprocess.Popen(
        [sh, ctl, "owner"], stdin=subprocess.DEVNULL, stdout=ends[1], stderr=ends[1], env=env
    )
    until = time.time() + 30
    while not os.path.exists(os.path.join(data, "ready")):
        assert time.time() < until, "it never began"
        time.sleep(0.01)
    time.sleep(0.1)
    child.terminate()
    try:
        said = child.communicate(timeout=seconds)[0] or b""
        return child.returncode == 143 and said == b""
    except subprocess.TimeoutExpired:
        child.kill()
        return False
    finally:
        if unread:
            for end in ends:
                os.close(end)


def bad(count, *how):
    with ThreadPoolExecutor(8) as pool:
        return [*pool.map(lambda _: stop(*how), range(count))].count(False)


print("quiet", bad(times, False, False, 10))
print("unread", bad(times, True, False, 10))
print("last word", bad(8, True, True, 20))
