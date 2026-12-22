module main

import os

// Name of the per-project ignore file, read from the scanned root.
const atlasignore_name = '.atlasignore'

struct IgnorePattern {
	segments []string // pattern split on '/', empty segments removed
	negate   bool     // `!pattern`: re-include something ignored earlier
	dir_only bool     // trailing '/': only matches directories
	anchored bool     // contains a '/': matched against the full path from the root
}

struct IgnoreRules {
pub:
	patterns []IgnorePattern
}

// Reads `<root>/.atlasignore`. A missing or unreadable file means "no extra rules".
fn load_ignore_rules(root string) &IgnoreRules {
	content := os.read_file(os.join_path(root, atlasignore_name)) or { return &IgnoreRules{} }
	return &IgnoreRules{
		patterns: parse_ignore_patterns(content)
	}
}

fn parse_ignore_patterns(content string) []IgnorePattern {
	mut patterns := []IgnorePattern{}
	for line in content.split_into_lines() {
		if p := parse_ignore_pattern(line) {
			patterns << p
		}
	}
	return patterns
}

// Supported syntax: blank lines and `# comments`, `!negation`, trailing `/` (directories
// only), leading or inner `/` (anchored to the root), `*`, `?`, `[a-z]` / `[!a-z]`,
// `**` as a whole path segment, and `\` to escape. Matching is case-sensitive.
fn parse_ignore_pattern(line string) ?IgnorePattern {
	mut s := line.trim_right('\r\n ')
	if s.len == 0 || s[0] == `#` {
		return none
	}

	mut negate := false
	if s[0] == `!` {
		negate = true
		s = s[1..]
	} else if s.len > 1 && s[0] == `\\` && (s[1] == `#` || s[1] == `!`) {
		s = s[1..]
	}

	mut dir_only := false
	if s.ends_with('/') {
		dir_only = true
		s = s.trim_right('/')
	}
	if s.len == 0 {
		return none
	}

	anchored := s.contains('/')
	mut segments := []string{}
	for part in s.split('/') {
		if part.len > 0 {
			segments << part
		}
	}
	if segments.len == 0 {
		return none
	}

	return IgnorePattern{
		segments: segments
		negate:   negate
		dir_only: dir_only
		anchored: anchored
	}
}

// parent_rel and rel are relative to the scan root. Paths are only built
// when the project actually has patterns, so the default path stays allocation-free.
fn (r &IgnoreRules) skip_dir(parent_rel string, name string) bool {
	default_ignored := name in ignored_dirs
	if r.patterns.len == 0 {
		return default_ignored
	}
	return r.apply(join_rel(parent_rel, name), name, true, default_ignored)
}

fn (r &IgnoreRules) skip_file(parent_rel string, name string, ext string) bool {
	default_ignored := is_ignored_file(name, ext)
	if r.patterns.len == 0 {
		return default_ignored
	}
	return r.apply(join_rel(parent_rel, name), name, false, default_ignored)
}

@[inline]
fn join_rel(parent string, name string) string {
	return if parent.len == 0 { name } else { '${parent}/${name}' }
}

fn (r &IgnoreRules) apply(rel_path string, name string, is_dir bool, default_ignored bool) bool {
	mut ignored := default_ignored
	mut segs := []string{}
	mut segs_ready := false

	for p in r.patterns {
		if p.dir_only && !is_dir {
			continue
		}
		// A pattern can only change the outcome if it flips the current state.
		if p.negate != ignored {
			continue
		}

		mut matched := false
		if p.anchored {
			if !segs_ready {
				mut path := rel_path
				$if windows {
					path = path.replace('\\', '/')
				}
				segs = path.split('/')
				segs_ready = true
			}
			matched = match_segments(p.segments, segs)
		} else {
			matched = glob_segment(p.segments[0], name)
		}

		if matched {
			ignored = !p.negate
		}
	}
	return ignored
}

// Matches pattern segments against path segments; `**` spans zero or more segments.
// A trailing `**` must match at least one segment (`a/**` does not match `a` itself).
fn match_segments(pat []string, path []string) bool {
	if pat.len == 0 {
		return path.len == 0
	}
	if pat[0] == '**' {
		if pat.len == 1 {
			return path.len > 0
		}
		for i in 0 .. path.len + 1 {
			if match_segments(pat[1..], path[i..]) {
				return true
			}
		}
		return false
	}
	if path.len == 0 {
		return false
	}
	return glob_segment(pat[0], path[0]) && match_segments(pat[1..], path[1..])
}

// Glob match within one path segment: `*`, `?`, `[...]` and `\` escapes.
fn glob_segment(pat string, s string) bool {
	mut pi := 0
	mut si := 0
	mut star_pi := -1
	mut star_si := 0

	for si < s.len {
		mut advanced := false
		if pi < pat.len {
			c := pat[pi]
			match c {
				`*` {
					star_pi = pi
					star_si = si
					pi++
					continue
				}
				`?` {
					pi++
					si++
					advanced = true
				}
				`[` {
					matched, next, valid := match_class(pat, pi, s[si])
					if valid {
						if matched {
							pi = next
							si++
							advanced = true
						}
					} else if s[si] == `[` {
						pi++
						si++
						advanced = true
					}
				}
				`\\` {
					if pi + 1 < pat.len {
						if pat[pi + 1] == s[si] {
							pi += 2
							si++
							advanced = true
						}
					} else if s[si] == `\\` {
						pi++
						si++
						advanced = true
					}
				}
				else {
					if c == s[si] {
						pi++
						si++
						advanced = true
					}
				}
			}
		}
		if advanced {
			continue
		}
		if star_pi >= 0 {
			pi = star_pi + 1
			star_si++
			si = star_si
			continue
		}
		return false
	}

	for pi < pat.len && pat[pi] == `*` {
		pi++
	}
	return pi == pat.len
}

// Parses `[...]` starting at `start`. Returns (matched, index after `]`, is_valid_class).
fn match_class(pat string, start int, ch u8) (bool, int, bool) {
	mut i := start + 1
	mut negate := false
	if i < pat.len && (pat[i] == `!` || pat[i] == `^`) {
		negate = true
		i++
	}

	mut matched := false
	mut first := true
	for i < pat.len {
		if pat[i] == `]` && !first {
			return matched != negate, i + 1, true
		}
		first = false

		mut lo := pat[i]
		if lo == `\\` && i + 1 < pat.len {
			i++
			lo = pat[i]
		}
		if i + 2 < pat.len && pat[i + 1] == `-` && pat[i + 2] != `]` {
			hi := pat[i + 2]
			if ch >= lo && ch <= hi {
				matched = true
			}
			i += 3
		} else {
			if ch == lo {
				matched = true
			}
			i++
		}
	}
	return false, 0, false
}
