package main

import (
	"io"
	"os"
	"syscall"
)

var stopSignals = []os.Signal{os.Interrupt, syscall.SIGTERM}

const modeNote = ""

func warnDir(string, io.Writer) {}
