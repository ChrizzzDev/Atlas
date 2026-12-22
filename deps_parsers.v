module main

fn parse_deps_line(raw_line string, mut st ParseFileState) {
	if raw_line.len == 0 {
		return
	}

	if st.extension == '.py' {
		parse_python_line(raw_line, mut st)
		return
	}

	if !isnil(st.lang_spec) {
		trimmed, next_block, next_quote, next_raw := strip_comments_and_strings(raw_line,
			st.in_block_comment, st.in_string_quote, st.in_raw_string, st.extension,
			st.lang_spec.line_comment, st.lang_spec.block_start, st.lang_spec.block_end,
			st.lang_spec.multiline_quotes)
		st.in_block_comment = next_block
		st.in_string_quote = next_quote
		st.in_raw_string = next_raw
		if trimmed.len > 0 {
			parse_custom_lang_line(trimmed, st.lang_spec, mut st)
		}
		return
	}

	trimmed, next_block, next_quote, next_raw := strip_c_comments_fast(raw_line, st.in_block_comment,
		st.in_string_quote, st.in_raw_string, st.extension)
	st.in_block_comment = next_block
	st.in_string_quote = next_quote
	st.in_raw_string = next_raw
	if trimmed.len == 0 {
		return
	}

	match st.extension {
		'.v' {
			parse_v_line(trimmed, mut st)
		}
		'.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs' {
			parse_jsts_line(trimmed, mut st)
		}
		'.go' {
			parse_go_line(trimmed, mut st)
		}
		'.rs' {
			parse_rust_line(trimmed, mut st)
		}
		'.c', '.h', '.cpp', '.cc', '.cxx', '.hpp', '.hh' {
			parse_c_cpp_line(trimmed, mut st)
		}
		'.java' {
			parse_java_line(trimmed, mut st)
		}
		'.cs' {
			parse_csharp_line(trimmed, mut st)
		}
		else {}
	}
}

@[inline]
fn is_multiline_quote_for_ext(ext string, q u8) bool {
	return match ext {
		'.v' { q == `"` || q == `'` }
		'.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs', '.go' { q == 96 }
		'.rs' { q == `"` }
		else { false }
	}
}

// Zero-allocation fast path for `//` and `/* ... */` + multi-line strings.
@[direct_array_access]
fn strip_c_comments_fast(line string, in_block_in bool, in_str_in u8, in_raw_in bool, ext string) (string, bool, u8, bool) {
	mut k := 0
	for k < line.len && (line[k] == ` ` || line[k] == `\t` || line[k] == `\r`) {
		k++
	}
	mut end := line.len
	for end > k && (line[end - 1] == ` ` || line[end - 1] == `\t` || line[end - 1] == `\r`) {
		end--
	}
	if k >= end {
		return '', in_block_in, in_str_in, in_raw_in
	}

	mut in_block := in_block_in
	mut str_quote := in_str_in
	mut is_raw := in_raw_in

	// Consume multi-line block comment / string continuations first with zero allocations.
	for k < end && (in_block || str_quote != 0) {
		if in_block {
			mut closed := false
			mut i := k
			for i + 1 < end {
				if line[i] == `*` && line[i + 1] == `/` {
					in_block = false
					k = i + 2
					closed = true
					break
				}
				i++
			}
			if !closed {
				return '', true, 0, false
			}
		} else {
			mut closed := false
			mut i := k
			for i < end {
				b := line[i]
				if !is_raw && b == `\\` {
					i += 2
					continue
				}
				if b == str_quote {
					str_quote = 0
					is_raw = false
					k = i + 1
					closed = true
					break
				}
				i++
			}
			if !closed {
				return '', false, str_quote, is_raw
			}
		}

		for k < end && (line[k] == ` ` || line[k] == `\t`) {
			k++
		}
	}

	if k >= end {
		return '', false, 0, false
	}

	// Whole-line `//` comment.
	if k + 1 < end && line[k] == `/` && line[k + 1] == `/` {
		return '', false, 0, false
	}

	// Scan remaining code in-place; only allocate if an inline `/* ... */` has trailing code.
	mut quote := u8(0)
	mut quote_raw := false
	mut i := k
	for i < end {
		b := line[i]

		if quote != 0 {
			if !quote_raw && b == `\\` {
				i += 2
				continue
			}
			if b == quote {
				quote = 0
				quote_raw = false
			}
			i++
			continue
		}

		if b == `'` && ext == '.rs' {
			if i + 2 < end && line[i + 2] == `'` {
				i += 3
				continue
			}
			if i + 3 < end && line[i + 1] == `\\` && line[i + 3] == `'` {
				i += 4
				continue
			}
			i++
			continue
		}

		if b == `"` || b == `'` || b == 96 {
			quote = b
			quote_raw = (ext == '.go' && b == 96)
				|| (ext == '.v' && i > k && line[i - 1] == `r`
					&& (i - 1 == k || !is_ident_byte(line[i - 2])))
			i++
			continue
		}

		if b == `/` && i + 1 < end {
			next := line[i + 1]
			if next == `/` {
				mut trim_end := i
				for trim_end > k && (line[trim_end - 1] == ` ` || line[trim_end - 1] == `\t`) {
					trim_end--
				}
				return line[k..trim_end], false, 0, false
			}
			if next == `*` {
				return strip_inline_block_comment(line, k, i, end, ext)
			}
		}

		i++
	}

	if quote != 0 && is_multiline_quote_for_ext(ext, quote) {
		return line[k..end], false, quote, quote_raw
	}
	return line[k..end], false, 0, false
}

// Slow path used only on lines that contain an inline `/* ... */` comment.
fn strip_inline_block_comment(line string, k int, first_comment int, end int, ext string) (string, bool, u8, bool) {
	mut out := []u8{cap: end - k}
	if first_comment > k {
		out << line[k..first_comment].bytes()
	}

	mut in_block := true
	mut quote := u8(0)
	mut quote_raw := false
	mut i := first_comment + 2

	for i < end {
		b := line[i]
		if in_block {
			if b == `*` && i + 1 < end && line[i + 1] == `/` {
				in_block = false
				i += 2
				continue
			}
			i++
			continue
		}
		if quote != 0 {
			out << b
			if !quote_raw && b == `\\` && i + 1 < end {
				out << line[i + 1]
				i += 2
				continue
			}
			if b == quote {
				quote = 0
				quote_raw = false
			}
			i++
			continue
		}
		if b == `"` || b == `'` || b == 96 {
			if !(b == `'` && ext == '.rs') {
				quote = b
				quote_raw = (ext == '.go' && b == 96)
					|| (ext == '.v' && i > k && line[i - 1] == `r`
						&& (i - 1 == k || !is_ident_byte(line[i - 2])))
			}
			out << b
			i++
			continue
		}
		if b == `/` && i + 1 < end {
			if line[i + 1] == `/` {
				break
			}
			if line[i + 1] == `*` {
				in_block = true
				i += 2
				continue
			}
		}
		out << b
		i++
	}

	mut carry_quote := u8(0)
	mut carry_raw := false
	if quote != 0 && is_multiline_quote_for_ext(ext, quote) {
		carry_quote = quote
		carry_raw = quote_raw
	}
	return out.bytestr().trim_space(), in_block, carry_quote, carry_raw
}

@[inline]
fn is_ident_byte(b u8) bool {
	return (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`) || b == `_`
}

// Strips comments and multi-line string continuation lines in one pass.
fn strip_comments_and_strings(line string, in_block_in bool, in_str_in u8, in_raw_in bool, ext string, line_comment string, block_start string, block_end string, ml_quotes string) (string, bool, u8, bool) {
	mut k := 0
	for k < line.len && (line[k] == ` ` || line[k] == `\t` || line[k] == `\r`) {
		k++
	}
	mut end := line.len
	for end > k && (line[end - 1] == ` ` || line[end - 1] == `\t` || line[end - 1] == `\r`) {
		end--
	}
	if k >= end {
		return '', in_block_in, in_str_in, in_raw_in
	}

	// Fast path when not inside a block comment or multi-line string:
	// skip lines that contain no comment markers or multi-line quote openers.
	if !in_block_in && in_str_in == 0 {
		if line_comment.len > 0 && line[k..end].starts_with(line_comment) {
			return '', false, 0, false
		}
		mut has_special := false
		for idx in k .. end {
			b := line[idx]
			if b == `/` || b == `"` || b == `'` || b == 96
				|| (line_comment.len > 0 && b == line_comment[0])
				|| (block_start.len > 0 && b == block_start[0]) {
				has_special = true
				break
			}
		}
		if !has_special {
			return line[k..end], false, 0, false
		}
	}

	mut in_block := in_block_in
	mut quote := in_str_in
	mut is_raw := in_raw_in
	// Continuation lines of a multi-line string should not emit string contents into `out`.
	mut suppress_quote_out := in_str_in != 0
	mut out := []u8{cap: end - k}
	mut i := k

	for i < end {
		b := line[i]

		if in_block {
			if block_end.len > 0 && line[i..end].starts_with(block_end) {
				in_block = false
				i += block_end.len
				continue
			}
			i++
			continue
		}

		if quote != 0 {
			if !suppress_quote_out {
				out << b
			}
			if !is_raw && b == `\\` && i + 1 < end {
				if !suppress_quote_out {
					out << line[i + 1]
				}
				i += 2
				continue
			}
			if b == quote {
				quote = 0
				is_raw = false
				suppress_quote_out = false
			}
			i++
			continue
		}

		if line_comment.len > 0 && line[i..end].starts_with(line_comment) {
			break
		}
		if block_start.len > 0 && line[i..end].starts_with(block_start) {
			in_block = true
			i += block_start.len
			continue
		}

		// In Rust, `'` is a lifetime (`'a`) or short char literal (`'x'`), never a multi-line string.
		if b == `'` && ext == '.rs' {
			if i + 2 < end && line[i + 2] == `'` {
				out << line[i..i + 3].u8()
				i += 3
				continue
			}
			if i + 3 < end && line[i + 1] == `\\` && line[i + 3] == `'` {
				out << line[i..i + 4].u8()
				i += 4
				continue
			}
			out << b
			i++
			continue
		}

		if b == `"` || b == `'` || b == 96 {
			quote = b
			suppress_quote_out = false
			// Raw strings: V `r'...'`/`r"..."` or Go backtick `` `...` ``
			is_raw = (ext == '.go' && b == 96)
				|| (ext == '.v' && i > k && line[i - 1] == `r`
					&& (i - 1 == k || !is_ident_byte(line[i - 2])))
			out << b
			i++
			continue
		}

		out << b
		i++
	}

	// Only carry `quote` across lines if this language supports multi-line strings for `quote`.
	mut carry_quote := u8(0)
	mut carry_raw := false
	if quote != 0 && ml_quotes.index_u8(quote) >= 0 {
		carry_quote = quote
		carry_raw = is_raw
	}

	return out.bytestr().trim_space(), in_block, carry_quote, carry_raw
}

@[inline]
fn first_ident_view(s string) string {
	mut i := 0
	for i < s.len {
		c := s[i]
		is_valid := (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`) || c == `_`
		if !is_valid {
			break
		}
		i++
	}
	return s[..i]
}

@[inline]
fn first_ident(s string) string {
	return first_ident_view(s).clone()
}

@[inline]
fn record_export(name string, mut st ParseFileState) {
	st.raw_deps.export_count++
	if st.collect_export_names {
		st.raw_deps.exports << name.clone()
	}
}

@[inline]
fn record_export_ident(s string, mut st ParseFileState) {
	name := first_ident_view(s)
	if name.len > 0 {
		record_export(name, mut st)
	}
}

fn extract_quoted_literal(s string) string {
	for i in 0 .. s.len {
		q := s[i]
		if q != `'` && q != `"` && q != `\x60` {
			continue
		}
		mut j := i + 1
		for j < s.len {
			if s[j] == `\\` {
				j += 2
				continue
			}
			if s[j] == q {
				return s[i + 1..j].clone()
			}
			j++
		}
		return ''
	}
	return ''
}

// --- V ---
fn parse_v_line(line string, mut st ParseFileState) {
	b0 := line[0]
	if b0 != `m` && b0 != `i` && b0 != `p` {
		return
	}

	if line.starts_with('module ') {
		mod_name := first_ident(line[7..].trim_space())
		if mod_name.len > 0 {
			st.raw_deps.module_name = mod_name
		}
		return
	}

	if line.starts_with('import ') {
		rest := line[7..].trim_space()
		// `import mod.sub { sym }` or `import mod as alias`
		mut end := 0
		for end < rest.len {
			c := rest[end]
			if c == ` ` || c == `\t` || c == `{` || c == `;` {
				break
			}
			end++
		}
		if end > 0 {
			st.raw_deps.imports << RawImport{
				raw: rest[..end].clone()
			}
		}
		return
	}

	if line.starts_with('pub ') {
		rest := line[4..].trim_space()
		for kw in ['fn ', 'struct ', 'enum ', 'interface ', 'type ', 'const '] {
			if rest.starts_with(kw) {
				after_kw := rest[kw.len..].trim_space()
				// Skip methods: `pub fn (r Receiver) name(...)` -> grab method name or skip?
				if kw == 'fn ' && after_kw.starts_with('(') {
					close_idx := after_kw.index_u8(`)`)
					if close_idx != -1 {
						record_export_ident(after_kw[close_idx + 1..].trim_space(), mut st)
					}
					return
				}
				record_export_ident(after_kw, mut st)
				return
			}
		}
	}
}

// --- TypeScript / JavaScript ---
fn parse_jsts_line(line string, mut st ParseFileState) {
	if st.in_js_multiline_import {
		if from_idx := find_from_clause(line) {
			spec := extract_quoted_literal(line[from_idx..])
			if spec.len > 0 {
				st.raw_deps.imports << RawImport{
					raw:         spec
					is_reexport: st.js_multiline_reexport
				}
			}
			st.in_js_multiline_import = false
			st.js_multiline_reexport = false
		}
		return
	}

	if line.starts_with('import ') || line.starts_with('import{') || line.starts_with("import'") || line.starts_with('import"') {
		// Handle `import type ...` too
		if from_idx := find_from_clause(line) {
			spec := extract_quoted_literal(line[from_idx..])
			if spec.len > 0 {
				st.raw_deps.imports << RawImport{
					raw: spec
				}
			}
			return
		}
		// Side-effect import: `import './polyfill'`
		if !line.contains('{') && !line.contains('*') && !line.contains('(') {
			spec := extract_quoted_literal(line[6..])
			if spec.len > 0 {
				st.raw_deps.imports << RawImport{
					raw: spec
				}
				return
			}
		}
		if !line.contains(';') && !line.contains('(') {
			st.in_js_multiline_import = true
			st.js_multiline_reexport = false
			return
		}
	}

	if line.starts_with('export ') || line.starts_with('export{') {
		if from_idx := find_from_clause(line) {
			spec := extract_quoted_literal(line[from_idx..])
			if spec.len > 0 {
				st.raw_deps.imports << RawImport{
					raw:         spec
					is_reexport: true
				}
			}
			return
		}
		if line.starts_with('export default') {
			record_export('default', mut st)
			return
		}
		rest := line[7..].trim_space()
		if rest.starts_with('{') {
			if !line.contains('}') {
				st.in_js_multiline_import = true
				st.js_multiline_reexport = true
				return
			}
			close := rest.index_u8(`}`)
			if close != -1 {
				for part in rest[1..close].split(',') {
					record_export_ident(part.trim_space(), mut st)
				}
			}
			return
		}
		for kw in ['async function ', 'function ', 'const ', 'let ', 'var ', 'class ', 'interface ',
			'type ', 'enum ', 'abstract class '] {
			if rest.starts_with(kw) {
				record_export_ident(rest[kw.len..].trim_space(), mut st)
				return
			}
		}
	}

	// Inline `require('...')` or dynamic `import('...')`
	extract_call_specifiers(line, 'require(', mut st.raw_deps.imports)
	extract_call_specifiers(line, 'import(', mut st.raw_deps.imports)

	if line.starts_with('module.exports') {
		record_export('default', mut st)
	} else if line.starts_with('exports.') {
		record_export_ident(line[8..], mut st)
	}
}

fn find_from_clause(line string) ?int {
	// Match ` from ` or `}from`
	if idx := line.index(' from ') {
		return idx + 6
	}
	if idx := line.index('}from') {
		return idx + 5
	}
	return none
}

fn extract_call_specifiers(line string, pattern string, mut imports []RawImport) {
	mut pos := 0
	for pos < line.len {
		idx := line.index_after(pattern, pos) or { break }
		arg_start := idx + pattern.len
		// Skip whitespace before quote
		mut qpos := arg_start
		for qpos < line.len && (line[qpos] == ` ` || line[qpos] == `\t`) {
			qpos++
		}
		if qpos < line.len && (line[qpos] == `'` || line[qpos] == `"`) {
			spec := extract_quoted_literal(line[qpos..])
			if spec.len > 0 {
				imports << RawImport{
					raw: spec
				}
			}
		}
		pos = arg_start
	}
}

// --- Go ---
fn parse_go_line(line string, mut st ParseFileState) {
	if !st.in_go_import_block {
		b0 := line[0]
		if b0 != `p` && b0 != `i` && b0 != `f` && b0 != `t` && b0 != `c` && b0 != `v` {
			return
		}
	}

	if line.starts_with('package ') {
		pkg := first_ident(line[8..].trim_space())
		if pkg.len > 0 {
			st.raw_deps.module_name = pkg
		}
		return
	}

	if st.in_go_import_block {
		if line.starts_with(')') {
			st.in_go_import_block = false
			return
		}
		spec := extract_quoted_literal(line)
		if spec.len > 0 {
			st.raw_deps.imports << RawImport{
				raw: spec
			}
		}
		return
	}

	if line.starts_with('import ') {
		rest := line[7..].trim_space()
		if rest.starts_with('(') {
			if !rest.contains(')') {
				st.in_go_import_block = true
			} else {
				spec := extract_quoted_literal(rest)
				if spec.len > 0 {
					st.raw_deps.imports << RawImport{
						raw: spec
					}
				}
			}
			return
		}
		spec := extract_quoted_literal(rest)
		if spec.len > 0 {
			st.raw_deps.imports << RawImport{
				raw: spec
			}
		}
		return
	}

	for kw in ['func ', 'type ', 'const ', 'var '] {
		if line.starts_with(kw) {
			name := first_ident(line[kw.len..].trim_space())
			if name.len > 0 && name[0] >= `A` && name[0] <= `Z` {
				record_export(name, mut st)
			}
			return
		}
	}
}

// --- Python ---
fn parse_python_line(raw_line string, mut st ParseFileState) {
	// If already inside a triple-quoted docstring/string, scan until closing `"""` or `'''`.
	if st.py_triple_quote != 0 {
		q := st.py_triple_quote
		mut i := 0
		for i < raw_line.len {
			if raw_line[i] == `\\` && i + 1 < raw_line.len {
				i += 2
				continue
			}
			if i + 2 < raw_line.len && raw_line[i] == q && raw_line[i + 1] == q
				&& raw_line[i + 2] == q {
				st.py_triple_quote = 0
				rest := raw_line[i + 3..].trim_space()
				if rest.len > 0 {
					parse_python_line(rest, mut st)
				}
				return
			}
			i++
		}
		return
	}

	mut k := 0
	for k < raw_line.len && (raw_line[k] == ` ` || raw_line[k] == `\t` || raw_line[k] == `\r`) {
		k++
	}
	if k >= raw_line.len || raw_line[k] == `#` {
		return
	}

	// Detect triple-quote openings (`"""` or `'''`) anywhere outside `#` comments.
	if raw_line[k..].contains('"""') || raw_line[k..].contains("'''") {
		mut quote := u8(0)
		mut i := k
		for i < raw_line.len {
			b := raw_line[i]
			if quote != 0 {
				if b == `\\` && i + 1 < raw_line.len {
					i += 2
					continue
				}
				if b == quote {
					quote = 0
				}
				i++
				continue
			}
			if b == `#` {
				break
			}
			if (b == `"` || b == `'`) && i + 2 < raw_line.len && raw_line[i + 1] == b
				&& raw_line[i + 2] == b {
				// Look for matching closing triple quote on the same line.
				mut j := i + 3
				mut closed := false
				for j < raw_line.len {
					if raw_line[j] == `\\` && j + 1 < raw_line.len {
						j += 2
						continue
					}
					if j + 2 < raw_line.len && raw_line[j] == b && raw_line[j + 1] == b
						&& raw_line[j + 2] == b {
						closed = true
						i = j + 3
						break
					}
					j++
				}
				if !closed {
					st.py_triple_quote = b
					return
				}
				continue
			}
			if b == `"` || b == `'` {
				quote = b
			}
			i++
		}
		return
	}

	b0 := raw_line[k]
	is_top_level := k == 0
	if !is_top_level && b0 != `i` && b0 != `f` {
		return
	}
	if is_top_level && b0 != `i` && b0 != `f` && b0 != `d` && b0 != `a` && b0 != `c` {
		return
	}

	if !raw_line[k..].contains('#') {
		mut end := raw_line.len
		for end > k && (raw_line[end - 1] == ` ` || raw_line[end - 1] == `\t`
			|| raw_line[end - 1] == `\r`) {
			end--
		}
		if k < end {
			parse_python_cleaned(raw_line[k..end], is_top_level, mut st)
		}
		return
	}

	mut out := []u8{cap: raw_line.len - k}
	mut quote := u8(0)
	mut i := k
	for i < raw_line.len {
		b := raw_line[i]
		if quote != 0 {
			out << b
			if b == `\\` && i + 1 < raw_line.len {
				out << raw_line[i + 1]
				i += 2
				continue
			}
			if b == quote {
				quote = 0
			}
			i++
			continue
		}
		if b == `'` || b == `"` {
			quote = b
			out << b
			i++
			continue
		}
		if b == `#` {
			break
		}
		out << b
		i++
	}

	trimmed := out.bytestr().trim_space()
	if trimmed.len > 0 {
		parse_python_cleaned(trimmed, is_top_level, mut st)
	}
}

fn parse_python_cleaned(trimmed string, is_top_level bool, mut st ParseFileState) {
	if trimmed.starts_with('import ') {
		rest := trimmed[7..].trim_space()
		for part in rest.split(',') {
			mod := part.trim_space().all_before(' ').trim_space()
			if mod.len > 0 {
				st.raw_deps.imports << RawImport{
					raw: mod.clone()
				}
			}
		}
		return
	}

	if trimmed.starts_with('from ') {
		if import_idx := trimmed.index(' import ') {
			mod := trimmed[5..import_idx].trim_space()
			if mod.len > 0 {
				st.raw_deps.imports << RawImport{
					raw: mod.clone()
				}
			}
		}
		return
	}

	if !is_top_level {
		return
	}

	for kw in ['async def ', 'def ', 'class '] {
		if trimmed.starts_with(kw) {
			name := first_ident(trimmed[kw.len..].trim_space())
			if name.len > 0 && name[0] != `_` {
				record_export(name, mut st)
			}
			return
		}
	}
}

// --- Rust ---
fn parse_rust_line(line string, mut st ParseFileState) {
	b0 := line[0]
	if b0 != `p` && b0 != `u` && b0 != `e` && b0 != `m` {
		return
	}

	if line.starts_with('use ') || line.starts_with('pub use ') {
		is_pub := line.starts_with('pub ')
		start := if is_pub { 8 } else { 4 }
		rest := line[start..].trim_space().trim_right(';')
		// Keep root path before `::` or `{`
		if rest.len > 0 {
			st.raw_deps.imports << RawImport{
				raw:         rest.clone()
				is_reexport: is_pub
			}
		}
		return
	}

	if line.starts_with('mod ') || line.starts_with('pub mod ') {
		is_pub := line.starts_with('pub ')
		start := if is_pub { 8 } else { 4 }
		rest := line[start..].trim_space()
		if rest.ends_with(';') {
			name := first_ident(rest)
			if name.len > 0 {
				st.raw_deps.imports << RawImport{
					raw: 'mod:${name}'
				}
				if is_pub {
					record_export(name, mut st)
				}
			}
			return
		}
	}

	if line.starts_with('extern crate ') {
		name := first_ident(line[13..].trim_space())
		if name.len > 0 {
			st.raw_deps.imports << RawImport{
				raw: name
			}
		}
		return
	}

	if line.starts_with('pub ') {
		rest := line[4..].trim_space()
		for kw in ['async fn ', 'fn ', 'struct ', 'enum ', 'trait ', 'type ', 'const ', 'static ',
			'mod '] {
			if rest.starts_with(kw) {
				record_export_ident(rest[kw.len..].trim_space(), mut st)
				return
			}
		}
	}
}
