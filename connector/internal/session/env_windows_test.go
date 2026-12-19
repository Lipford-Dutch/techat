package session

import (
	"strings"
	"testing"

	"github.com/Lipford-Dutch/techat/connector/internal/api"
)

func TestEnvCaseInsensitive(t *testing.T) {
	env, _ := Env([]string{"Token=old", "Techat_Room=old"}, "https://example.org", api.Work{}, "marker", []string{"TOKEN"}, nil)
	if strings.Contains(strings.Join(env, "\n"), "=old") {
		t.Fatal("stale value inherited")
	}
}
