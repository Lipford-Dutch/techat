"""Runs a command with standard output as a pipe that does not wait for its reader.

A pipe can be that way because of another program that has it open. Whatever is
written too fast then fails with EAGAIN. Arguments: the file to put what arrives
in, then the command. Prints its exit status, and what it said.
"""

import os
import subprocess
import sys
import time

target, command = sys.argv[1], sys.argv[2:]
reading, writing = os.pipe()
os.set_blocking(writing, False)
started = subprocess.Popen(command, stdout=writing, stderr=subprocess.PIPE)
os.close(writing)
with open(target, "wb") as out:
    # Until the pipe is full: the reader is late.
    time.sleep(3)
    while part := os.read(reading, 65536):
        out.write(part)
print("status", started.wait())
print(started.stderr.read().decode(), end="")
