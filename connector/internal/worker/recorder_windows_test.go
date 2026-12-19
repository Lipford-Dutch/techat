package worker

import (
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// Reuse the test binary so the recorder sees the exact Windows argv and stdin.
func TestMain(m *testing.M) {
	root := os.Getenv("TECHAT_TEST_RECORD")
	if root == "" {
		os.Exit(m.Run())
	}
	dir := filepath.Join(root, strconv.Itoa(os.Getpid()))
	if err := os.Mkdir(dir, 0700); err != nil {
		panic(err)
	}
	pwd, err := os.Getwd()
	if err != nil {
		panic(err)
	}
	pwd, err = filepath.EvalSymlinks(pwd)
	if err != nil {
		panic(err)
	}
	input, err := io.ReadAll(os.Stdin)
	if err != nil {
		panic(err)
	}
	var args strings.Builder
	for _, arg := range os.Args[1:] {
		args.WriteString(arg)
		args.WriteByte(0)
	}
	for name, data := range map[string]string{"args": args.String(), "stdin": string(input), "pwd": pwd, "env": strings.Join(os.Environ(), "\n")} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(data), 0600); err != nil {
			panic(err)
		}
	}
	os.Exit(0)
}
