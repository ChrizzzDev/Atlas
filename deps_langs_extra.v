module main

@[inline]
fn check_c_header_export(rest string, mut st ParseFileState) {
	after := rest.trim_space()
	name := first_ident_view(after)
	if name.len == 0 {
		return
	}
	tail := after[name.len..].trim_space()
	// Avoid variable declarations like `struct Foo bar;`
	if tail.len == 0 || tail[0] == `{` || tail[0] == `:` || tail[0] == `;` {
		record_export(name, mut st)
	}
}

// ----- C/C++ -----
fn parse_c_cpp_line(line string, mut st ParseFileState) {
	b0 := line[0]

	match b0 {
		`#` {
			// Skip `#define`, `#if`, `#ifdef`, `#endif`, `#pragma`, etc. without trimming.
			mut j := 1
			for j < line.len && (line[j] == ` ` || line[j] == `\t`) {
				j++
			}
			if j + 7 < line.len && line[j] == `i` && line[j + 1] == `n`
				&& line[j..].starts_with('include') {
				rest := line[j + 7..].trim_space()
				if rest.starts_with('"') {
					inc := extract_quoted_literal(rest)
					if inc.len > 0 {
						st.raw_deps.imports << RawImport{
							raw: 'quoted:${inc}'
						}
					}
				} else if rest.starts_with('<') {
					close := rest.index_u8(`>`)
					if close > 1 {
						st.raw_deps.imports << RawImport{
							raw: 'angle:${rest[1..close].trim_space()}'
						}
					}
				}
			}
		}
		`e` {
			if line.starts_with('export ') {
				rest := line[7..].trim_space()
				if rest.starts_with('module ') {
					mod_name := first_ident(rest[7..].trim_space())
					if mod_name.len > 0 {
						st.raw_deps.module_name = mod_name
					}
					return
				}
				if rest.starts_with('import ') {
					mod_name := rest[7..].trim_space().trim_right(';').trim_space()
					if mod_name.len > 0 {
						st.raw_deps.imports << RawImport{
							raw: 'cppmod:${mod_name}'
						}
					}
					return
				}
				for kw in ['class ', 'struct ', 'enum class ', 'enum '] {
					if rest.starts_with(kw) {
						record_export_ident(rest[kw.len..].trim_space(), mut st)
						return
					}
				}
				return
			}
			if st.is_c_header {
				if line.starts_with('enum class ') {
					check_c_header_export(line[11..], mut st)
				} else if line.starts_with('enum ') {
					check_c_header_export(line[5..], mut st)
				}
			}
		}
		`c` {
			if st.is_c_header && line.starts_with('class ') {
				check_c_header_export(line[6..], mut st)
			}
		}
		`s` {
			if st.is_c_header && line.starts_with('struct ') {
				check_c_header_export(line[7..], mut st)
			}
		}
		else {}
	}
}

// ----- Java -----
fn parse_java_line(line string, mut st ParseFileState) {
	b0 := line[0]
	if b0 != `p` && b0 != `i` {
		return
	}

	if line.starts_with('package ') {
		pkg := line[8..].trim_space().trim_right(';').trim_space()
		if pkg.len > 0 {
			st.raw_deps.module_name = pkg.clone()
		}
		return
	}

	if line.starts_with('import ') {
		mut rest := line[7..].trim_space().trim_right(';').trim_space()
		if rest.starts_with('static ') {
			rest = rest[7..].trim_space()
		}
		if rest.len > 0 {
			st.raw_deps.imports << RawImport{
				raw: rest.clone()
			}
		}
		return
	}

	if line.starts_with('public ') {
		rest := line[7..].trim_space()
		for kw in ['abstract class ', 'final class ', 'sealed class ', 'non-sealed class ',
			'static class ', 'class ', 'interface ', 'enum ', 'record ', '@interface '] {
			if rest.starts_with(kw) {
				record_export_ident(rest[kw.len..].trim_space(), mut st)
			}
		}
	}
}

// ----- C# -----
fn parse_csharp_line(line string, mut st ParseFileState) {
	b0 := line[0]
	if b0 != `n` && b0 != `u` && b0 != `g` && b0 != `p` {
		return
	}

	if line.starts_with('namespace ') {
		ns := line[10..].trim_space().trim_right('{').trim_right(';').trim_space()
		if ns.len > 0 {
			st.raw_deps.module_name = ns.clone()
		}
		return
	}

	mut is_using := false
	mut after_using := ''

	if line.starts_with('global using ') {
		is_using = true
		after_using = line[13..].trim_space()
	} else if line.starts_with('using ') {
		is_using = true
		after_using = line[6..].trim_space()
	}

	if is_using {
		// Ignore `using (var stream = ...)` statements inside methods
		if after_using.len == 0 || after_using[0] == `(` {
			return
		}

		mut spec := after_using.trim_right(';').trim_space()
		if spec.starts_with('static ') {
			spec = spec[7..].trim_space()
		}

		eq := spec.index_u8(`=`)
		if eq >= 0 {
			spec = spec[eq + 1..].trim_space()
		}
		if spec.starts_with('global::') {
			spec = spec[8..]
		}
		if spec.len > 0 {
			st.raw_deps.imports << RawImport{
				raw: spec.clone()
			}
		}
		return
	}

	if line.starts_with('public ') {
		rest := line[7..].trim_space()
		for kw in ['partial class ', 'sealed class ', 'abstract class ', 'static class ', 'class ',
			'readonly struct ', 'partial struct ', 'struct ', 'partial interface ', 'interface ',
			'enum ', 'sealed record', 'record struct ', 'record ', 'delegate '] {
			if rest.starts_with(kw) {
				record_export_ident(rest[kw.len..].trim_space(), mut st)
				return
			}
		}
	}
}
