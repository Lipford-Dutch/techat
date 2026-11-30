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
	prefix := ""
	for i, part := range parts {
		if i < len(parts)-1 {
			// Reuse the index the current table has for this parent.
			idx := parentIndex(current, append([]string{}, parts[:i+1]...))
			prefix = join(prefix, fmt.Sprintf("%s.%d", part, idx))
			continue
		}
		key := join(prefix, part)
		idx := counts[key]
		counts[key] = idx + 1
		prefix = join(prefix, fmt.Sprintf("%s.%d", part, idx))
	}
	return prefix
}

// parentIndex finds the index current holds for the parent path parts, or 0.
func parentIndex(current string, parts []string) int {
	segs := strings.Split(current, ".")
	j := 0
	for i := 0; i+1 < len(segs) && j < len(parts); i += 2 {
		if segs[i] != parts[j] {
			return 0
		}
		if j == len(parts)-1 {
			var idx int
			fmt.Sscan(segs[i+1], &idx)
			return idx
		}
		j++
	}
	return 0
}

func join(a, b string) string {
	if a == "" {
		return b
	}
	return a + "." + b
}
