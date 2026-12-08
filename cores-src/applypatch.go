// applypatch applies a `git diff` style unified patch (the xray-neo / sing-box-neo patches) to the current directory
// with nothing but the Go standard library — the Docker build stage (golang:alpine) has neither git nor patch.
// Strict: every hunk's context and removed lines must match exactly (searched near the stated line), else it fails
// without writing anything.
//
//	go build -o /usr/local/bin/applypatch scripts/applypatch.go && cd src && applypatch ../x.patch
package main

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type hunk struct {
	oldStart         int
	oldLeft, newLeft int      // lines of the hunk still to read
	lines            []string // " ctx", "-old", "+new"
}

// count reads "l,s" (s defaults to 1).
func count(r string) (int, int, error) {
	a, b, found := strings.Cut(r, ",")
	l, err := strconv.Atoi(a)
	if err != nil {
		return 0, 0, err
	}
	n := 1
	if found {
		if n, err = strconv.Atoi(b); err != nil {
			return 0, 0, err
		}
	}
	return l, n, nil
}

type filePatch struct {
	oldPath, newPath string
	hunks            []hunk
}

func parse(path string) ([]*filePatch, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var out []*filePatch
	var cur *filePatch
	var h *hunk
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<24)
	for sc.Scan() {
		l := sc.Text()
		switch {
		case strings.HasPrefix(l, "diff --git "):
			cur = &filePatch{}
			out = append(out, cur)
			h = nil
		case cur == nil:
		case h == nil && strings.HasPrefix(l, "--- "):
			cur.oldPath = strings.TrimPrefix(strings.TrimPrefix(l, "--- "), "a/")
		case h == nil && strings.HasPrefix(l, "+++ "):
			cur.newPath = strings.TrimPrefix(strings.TrimPrefix(l, "+++ "), "b/")
		case strings.HasPrefix(l, "@@ "):
			// @@ -l,s +l,s @@
			f := strings.Fields(l)
			if len(f) < 3 {
				return nil, fmt.Errorf("bad hunk header %q", l)
			}
			ol, on, err1 := count(strings.TrimPrefix(f[1], "-"))
			_, nn, err2 := count(strings.TrimPrefix(f[2], "+"))
			if err1 != nil || err2 != nil {
				return nil, fmt.Errorf("bad hunk header %q", l)
			}
			cur.hunks = append(cur.hunks, hunk{oldStart: ol, oldLeft: on, newLeft: nn})
			h = &cur.hunks[len(cur.hunks)-1]
		case h != nil && (h.oldLeft > 0 || h.newLeft > 0):
			if l == "" {
				l = " " // a context line whose trailing space was stripped
			}
			switch l[0] {
			case ' ':
				h.oldLeft--
				h.newLeft--
			case '-':
				h.oldLeft--
			case '+':
				h.newLeft--
			default:
				return nil, fmt.Errorf("%s: bad hunk line %q", cur.newPath, l)
			}
			h.lines = append(h.lines, l)
		case strings.HasPrefix(l, `\`):
			return nil, fmt.Errorf("%s: \"no newline at end of file\" is not supported", cur.newPath)
		default:
			h = nil // index / mode lines between files
		}
	}
	return out, sc.Err()
}

func apply(fp *filePatch) ([]byte, error) {
	var lines []string
	if fp.oldPath != "/dev/null" {
		b, err := os.ReadFile(fp.oldPath)
		if err != nil {
			return nil, err
		}
		s := string(b)
		if !strings.HasSuffix(s, "\n") {
			return nil, fmt.Errorf("%s: no newline at the end", fp.oldPath)
		}
		lines = strings.Split(strings.TrimSuffix(s, "\n"), "\n")
		if s == "\n" {
			lines = []string{""}
		}
	}
	shift := 0
	for _, h := range fp.hunks {
		var old, repl []string
		for _, l := range h.lines {
			switch l[0] {
			case ' ':
				old, repl = append(old, l[1:]), append(repl, l[1:])
			case '-':
				old = append(old, l[1:])
			case '+':
				repl = append(repl, l[1:])
			}
		}
		want := h.oldStart - 1 + shift
		if len(old) == 0 {
			want = h.oldStart + shift // pure insertion after line oldStart
		}
		at := -1
		for d := 0; d <= len(lines) && at < 0; d++ {
			for _, p := range []int{want - d, want + d} {
				if p >= 0 && p+len(old) <= len(lines) && equal(lines[p:p+len(old)], old) {
					at = p
					break
				}
			}
		}
		if at < 0 {
			return nil, fmt.Errorf("%s: hunk at line %d does not match", fp.newPath, h.oldStart)
		}
		next := append([]string{}, lines[:at]...)
		next = append(next, repl...)
		lines = append(next, lines[at+len(old):]...)
		shift += len(repl) - len(old)
	}
	if len(lines) == 0 {
		return []byte{}, nil
	}
	return []byte(strings.Join(lines, "\n") + "\n"), nil
}

func equal(a, b []string) bool {
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: applypatch <file.patch>  (in the source directory)")
		os.Exit(2)
	}
	files, err := parse(os.Args[1])
	if err == nil && len(files) == 0 {
		err = fmt.Errorf("no file in the patch")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "applypatch:", err)
		os.Exit(1)
	}
	results := make([][]byte, len(files))
	for i, fp := range files {
		if fp.newPath == "/dev/null" {
			continue
		}
		if results[i], err = apply(fp); err != nil {
			fmt.Fprintln(os.Stderr, "applypatch:", err)
			os.Exit(1)
		}
	}
	for i, fp := range files {
		if fp.newPath == "/dev/null" {
			if err := os.Remove(fp.oldPath); err != nil {
				fmt.Fprintln(os.Stderr, "applypatch:", err)
				os.Exit(1)
			}
			continue
		}
		if err := os.MkdirAll(filepath.Dir(fp.newPath), 0o755); err != nil {
			fmt.Fprintln(os.Stderr, "applypatch:", err)
			os.Exit(1)
		}
		if err := os.WriteFile(fp.newPath, results[i], 0o644); err != nil {
			fmt.Fprintln(os.Stderr, "applypatch:", err)
			os.Exit(1)
		}
	}
	fmt.Printf("applypatch: %d files\n", len(files))
}
