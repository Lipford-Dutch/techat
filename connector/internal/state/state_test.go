package state

import "testing"

func TestExclusiveAndDurable(t *testing.T) {
	dir := t.TempDir()
	s, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	if second, err := Open(dir); err == nil {
		second.Close()
		t.Fatal("second connector acquired lock")
	}
	for _, phase := range []string{Starting, Running} {
		if err := s.Put(Record{Server: "test", ID: "1", Phase: phase}); err != nil {
			t.Fatal(err)
		}
	}
	s.Close()
	reopened, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if len(reopened.List("test", Running)) != 1 {
		t.Fatal("replacement lost")
	}
}
