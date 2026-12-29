package config

import (
	"bufio"
	"bytes"
	"fmt"
	"regexp"
	"strings"
)

var (
	arrayHeaderRe = regexp.MustCompile(`^\[\[\s*([A-Za-z0-9_.\s-]+?)\s*\]\]`)
	tableHeaderRe = regexp.MustCompile(`^\[\s*([A-Za-z0-9_.\s-]+?)\s*\]`)
	keyLineRe     = regexp.MustCompile(`^([A-Za-z0-9_-]+)\s*=`)
)

// scanLines maps key paths such as "servers.0.agents.1.command" to the line
// that sets them, so a problem found after decoding can name its line. It
// understands the plain layout the sample uses ([[tables]] and key = value);
// anything else falls back to the nearest table, or to no line.
func scanLines(data []byte) map[string]int {
	lines := map[string]int{}
	counts := map[string]int{} // array header path with parent indices -> next index
	current := ""              // the indexed path of the current table
	sc := bufio.NewScanner(bytes.NewReader(data))
	sc.Buffer(make([]byte, 64*1024), 1024*1024)
	n := 0
	for sc.Scan() {
		n++
		line := strings.TrimSpace(sc.Text())
		if m := arrayHeaderRe.FindStringSubmatch(line); m != nil {
			current = indexedPath(m[1], current, counts)
			lines[current] = n
			continue
		}
		if m := tableHeaderRe.FindStringSubmatch(line); m != nil {
			current = strings.ReplaceAll(m[1], " ", "")
			lines[current] = n
			continue
		}
		if m := keyLineRe.FindStringSubmatch(line); m != nil {
			key := m[1]
			if current != "" {
				key = current + "." + key
			}
			if _, ok := lines[key]; !ok {
				lines[key] = n
			}
		}
	}
	return lines
}

// indexedPath turns the header "servers.agents" into "servers.0.agents.2",
// numbering each array of tables under the parent it belongs to.
func indexedPath(header, current string, counts map[string]int) string {
	parts := strings.Split(strings.ReplaceAll(header, " ", ""), ".")
	parents := strings.Split(current, ".")
	prefix := ""
	for _, part := range parts[:len(parts)-1] {
		// Reuse indices only while the current path matches this parent.
		idx := 0
		if len(parents) >= 2 && parents[0] == part {
			fmt.Sscan(parents[1], &idx)
			parents = parents[2:]
		} else {
			parents = nil
		}
		prefix += fmt.Sprintf("%s.%d.", part, idx)
	}
	key := prefix + parts[len(parts)-1]
	idx := counts[key]
	counts[key]++
	return fmt.Sprintf("%s.%d", key, idx)
}
