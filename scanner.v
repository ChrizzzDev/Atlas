module main

import os
import sync
import runtime

#include <string.h>

fn C.memchr(s voidptr, c int, n uint) voidptr

struct DirTask {
	full_path string
	rel_path  string
	top_dir   string
}

struct DirWorkQueue {
mut:
	tasks  []DirTask
	active int
	done   bool
	mu     sync.Mutex
	cond   &sync.Cond = unsafe { nil }
}

// Non-allocating extension view into `name` (mirrors os.file_ext semantics).
@[inline]
fn ext_slice(name string) string {
	mut pos := name.len - 1
	for pos >= 0 {
		if name[pos] == `.` {
			return name[pos..]
		}
		pos--
	}
	return ''
}

// Checks for NUL via libc SIMD memchr, then counts '\n' using borrow-free 64-bit SWAR.
@[direct_array_access]
fn count_newlines_and_check_binary(data &u8, n int) (int, bool) {
	if n <= 0 {
		return 0, false
	}
	if C.memchr(data, 0, uint(n)) != unsafe { nil } {
		return 0, true
	}

	mut lines := 0
	mut i := 0

	// 64-bit SWAR: process 8 bytes per iteration, accumulate in lanes up to 255 words.
	nl_mask := u64(0x0a0a0a0a0a0a0a0a)
	sevens := u64(0x7f7f7f7f7f7f7f7f)
	highs := u64(0x8080808080808080)
	ones := u64(0x0101010101010101)

	// Align pointer to 8 bytes to avoid unaligned UB.
	mut addr := uint(data)
	for i < n && (addr & 7) != 0 {
		unsafe {
			lines += int(data[i] == `\n`)
		}
		i++
		addr++
	}

	for i + 8 <= n {
		mut acc := u64(0)
		// Batch up to 255 words before horizontal sum so each byte lane <= 255.
		mut batch := 0
		for i + 8 <= n && batch < 255 {
			w := unsafe { *(&u64(&data[i])) }
			x := w ^ nl_mask
			m := (~(((x & sevens) + sevens) | x)) & highs
			acc += m >> 7
			i += 8
			batch++
		}
		lines += int((acc * ones) >> 56)
	}

	for i < n {
		unsafe {
			lines += int(data[i] == `\n`)
		}
		i++
	}

	return lines, false
}

const ignored_dirs = {
	'.git':          true
	'node_modules':  true
	'dist':          true
	'build':         true
	'target':        true
	'bin':           true
	'coverage':      true
	'.cache':        true
	'.tmp':          true
	'.next':         true
	'.nuxt':         true
	'.svelte-kit':   true
	'.turbo':        true
	'.parcel-cache': true
	'.pytest_cache': true
	'.mypy_cache':   true
	'.ruff_cache':   true
	'__pycache__':   true
	'.venv':         true
	'venv':          true
}

const ignored_file_names = {
	'.DS_Store': true
	'Thumbs.db': true
}

const ignored_file_extensions = {
	'.exe':         true
	'.dll':         true
	'.so':          true
	'.class':       true
	'.o':           true
	'.pyc':         true
	'.pyo':         true
	'.a':           true
	'.dylib':       true
	'.obj':         true
	'.lib':         true
	'.map':         true
	'.log':         true
	'.lockb':       true
	'.gitignore':   true
	'.atlasignore': true
}

struct FileScan {
	size      i64
	lines     int
	is_binary bool
}

// File analyzers receive borrowed chunks while Atlas counts lines and size.
// A chunk is only valid until the next read. Keep per-file results provisional
// until finish_file, because a later chunk can reveal a binary file or fail.
pub interface FileAnalyzer {
mut:
	start_file(path string, extension string)
	consume_chunk(chunk []u8)
	finish_file(file FileInfo)
	discard_file()
}

struct NoopFileAnalyzer {}

fn (mut _ NoopFileAnalyzer) start_file(_ string, _ string) {}

fn (mut _ NoopFileAnalyzer) consume_chunk(_ []u8) {}

fn (mut _ NoopFileAnalyzer) finish_file(_ FileInfo) {}

fn (mut _ NoopFileAnalyzer) discard_file() {}

struct ScanOptions {
pub mut:
	self_path    string
	max_depth    int // 0 = no limit
	read_content bool
	rules        &IgnoreRules = unsafe { nil }
}

enum ScanEntryKind {
	unknown
	file
	directory
	link
}

struct ScanEntry {
	name string
	kind ScanEntryKind
}

fn list_scan_entries(path string) ![]ScanEntry {
	$if linux {
		return list_scan_entries_linux(path)
	} $else {
		names := os.ls(path)!
		mut entries := []ScanEntry{cap: names.len}
		for name in names {
			entries << ScanEntry{ name: name }
		}
		return entries
	}
}

fn scan_file_contents[A FileAnalyzer](path string, relative_path string, extension string, mut buffer []u8, mut analyzer A) ?FileScan {
	mut file := os.open(path) or { return none }
	defer { file.close() }
	analyzer.start_file(relative_path, extension)

	mut total_size := i64(0)
	mut lines := 0
	mut last_byte := u8(0)

	for {
		m := file.read(mut buffer) or {
			if err is os.Eof {
				break
			}
			analyzer.discard_file()
			return none
		}
		if m == 0 {
			break
		}

		total_size += i64(m)
		chunk_lines, is_bin := count_newlines_and_check_binary(&u8(buffer.data), m)
		if is_bin {
			analyzer.discard_file()
			return FileScan{
				is_binary: true
			}
		}
		lines += chunk_lines
		last_byte = buffer[m - 1]
		analyzer.consume_chunk(buffer[..m])
	}

	if total_size > 0 && last_byte != `\n` {
		lines++
	}

	return FileScan{
		size:      total_size
		lines:     lines
		is_binary: false
	}
}

@[inline]
fn is_ignored_file(name string, ext string) bool {
	return name in ignored_file_names || ext in ignored_file_extensions
}

pub fn scan_project(root string) !Project {
	mut analyzer := NoopFileAnalyzer{}
	return scan_project_with_analyzer(root, mut analyzer)
}

pub fn scan_project_structure(root string, max_depth int) !Project {
	mut analyzer := NoopFileAnalyzer{}
	return scan_project_with_options(root, ScanOptions{ max_depth: max_depth, read_content: false }, mut analyzer)
}

// Consumers such as dependency analysis can inspect files during the scan
// without reopening them. Only finish_file confirms an accepted text file.
pub fn scan_project_with_analyzer[A FileAnalyzer](root string, mut analyzer A) !Project {
	return scan_project_with_options(root, ScanOptions{ read_content: true }, mut analyzer)
}

fn scan_project_with_options[A FileAnalyzer](root string, opts_in ScanOptions, mut analyzer A) !Project {
	if !os.exists(root) || !os.is_dir(root) {
		return error('invalid root')
	}

	abs_path := os.abs_path(root)
	mut opts := opts_in
	opts.self_path = os.abs_path(os.executable())
	opts.rules = load_ignore_rules(abs_path)

	mut project := Project{
		root: abs_path
		name: os.base(abs_path)
	}

	mut buffer := []u8{len: if opts.read_content { 32000 } else { 0 }}
	scan_directory(project.root, '', 0, opts, mut project, mut buffer, mut analyzer)

	return project
}

fn scan_directory[A FileAnalyzer](path string, relative_path string, depth int, opts ScanOptions, mut ctx Project, mut buffer []u8, mut analyzer A) {
	entries := list_scan_entries(path) or { return }
	sep := os.path_separator

	for entry in entries {
		if entry.kind == .link {
			continue
		}

		mut is_directory := entry.kind == .directory
		mut full_path := ''

		if entry.kind == .unknown {
			full_path = if path.ends_with(sep) {
				'${path}${entry.name}'
			} else {
				'${path}${sep}${entry.name}'
			}

			$if windows {
				if os.is_link(full_path) {
					continue
				}

				is_directory = os.is_dir(full_path)
			} $else {
				metadata := os.lstat(full_path) or { continue }
				kind := metadata.get_filetype()
				if kind == .symbolic_link {
					continue
				}
				if kind == .directory {
					is_directory = true
				} else if kind != .regular {
					continue
				}
			}
		}

		if is_directory {
			if opts.rules.skip_dir(relative_path, entry.name) {
				continue
			}

			dir_path := if relative_path == '' {
				entry.name
			} else {
				'${relative_path}${sep}${entry.name}'
			}
			ctx.directories << dir_path

			if opts.max_depth <= 0 || depth + 1 < opts.max_depth {
				if full_path.len == 0 {
					full_path = if path.ends_with(sep) {
						'${path}${entry.name}'
					} else {
						'${path}${sep}${entry.name}'
					}
				}
				scan_directory(full_path, dir_path, depth + 1, opts, mut ctx, mut buffer, mut analyzer)
			}
			continue
		}

		if opts.rules.skip_file(relative_path, entry.name, ext_slice(entry.name)) {
			continue
		}

		if full_path.len == 0 {
			full_path = if path.ends_with(sep) {
				'${path}${entry.name}'
			} else {
				'${path}${sep}${entry.name}'
			}
		}

		if full_path == opts.self_path {
			continue
		}

		file_path := if relative_path == '' {
			entry.name
		} else {
			'${relative_path}${sep}${entry.name}'
		}

		if !opts.read_content {
			ctx.files << FileInfo{
				path: file_path
			}
			continue
		}

		ext := ext_slice(entry.name)
		scan := scan_file_contents(full_path, file_path, ext, mut buffer, mut analyzer) or { continue }
		if scan.is_binary {
			continue
		}

		file_info := FileInfo{
			path:      file_path
			extension: ext
			size:      scan.size
			lines:     scan.lines
		}
		ctx.files << file_info
		analyzer.finish_file(file_info)
	}
}

@[inline]
fn flush_dir_stats(top_dir string, files int, size i64, lines int, mut summary ProjectSummary) {
	if top_dir == '' || files == 0 {
		return
	}

	if top_dir in summary.dir_stats {
		mut st := summary.dir_stats[top_dir]
		st.files += files
		st.size += size
		st.lines += lines
		summary.dir_stats[top_dir] = st
	} else {
		summary.dir_stats[top_dir] = DirStat{
			name:  top_dir
			files: files
			size:  size
			lines: lines
		}
	}
}

@[inline]
fn record_file_summary(rel_path string, name string, ext string, size i64, lines int, collect_ext bool, mut summary ProjectSummary) {
	summary.files++
	summary.size += size
	summary.lines += lines

	lang_name := language_extensions[ext] or { 'Other' }
	summary.languages[lang_name]++

	category := categorize_file_parts(rel_path, name, ext)
	summary.file_types[category]++

	if collect_ext {
		if ext in summary.extension_stats {
			mut st := summary.extension_stats[ext]
			st.files++
			st.lines += lines
			st.size += size
			summary.extension_stats[ext] = st
		} else {
			ext_owned := ext
			summary.extension_stats[ext_owned] = ExtensionStat{
				extension: ext_owned
				files:     1
				lines:     lines
				size:      size
			}
		}
	}
}

fn scan_summary_dir_generic(full_path string, rel_path string, top_dir string, self_path string, rules &IgnoreRules, collect_ext bool, mut buffer []u8, mut summary ProjectSummary, mut subdirs []DirTask) {
	entries := list_scan_entries(full_path) or { return }
	sep := os.path_separator

	mut dir_files := 0
	mut dir_size := i64(0)
	mut dir_lines := 0

	for entry in entries {
		if entry.kind == .link {
			continue
		}
		entry_full := if full_path.ends_with(sep) {
			'${full_path}${entry.name}'
		} else {
			'${full_path}${sep}${entry.name}'
		}
		mut is_dir := entry.kind == .directory

		if entry.kind == .unknown {
			$if windows {
				if os.is_link(entry_full) {
					continue
				}
				is_dir = os.is_dir(entry_full)
			} $else {
				metadata := os.lstat(entry_full) or { continue }
				ft := metadata.get_filetype()
				if ft == .symbolic_link {
					continue
				}
				if ft == .directory {
					is_dir = true
				} else if ft != .regular {
					continue
				}
			}
		}

		if is_dir {
			if rules.skip_dir(rel_path, entry.name) {
				continue
			}
			child_top := if top_dir.len == 0 { entry.name } else { top_dir }
			child_rel := if rel_path.len == 0 {
				entry.name
			} else {
				'${rel_path}${sep}${entry.name}'
			}
			summary.directories++
			subdirs << DirTask{
				full_path: entry_full
				rel_path:  child_rel
				top_dir:   child_top
			}
			continue
		}

		if entry_full == self_path {
			continue
		}
		ext := ext_slice(entry.name)
		if rules.skip_file(rel_path, entry.name, ext) {
			continue
		}

		mut noop := NoopFileAnalyzer{}
		scan := scan_file_contents(entry_full, '', '', mut buffer, mut noop) or { continue }
		if scan.is_binary {
			continue
		}

		dir_files++
		dir_size += scan.size
		dir_lines += scan.lines
		record_file_summary(rel_path, entry.name, ext, scan.size, scan.lines, collect_ext,
			mut summary)
	}

	flush_dir_stats(top_dir, dir_files, dir_size, dir_lines, mut summary)
}

fn summary_worker(mut q DirWorkQueue, self_path string, self_dir string, self_name string, rules &IgnoreRules, collect_ext bool, mut out_summary ProjectSummary) {
	mut buffer := []u8{len: 32768}
	mut subdirs := []DirTask{cap: 32}

	for {
		q.mu.lock()
		for q.tasks.len == 0 && !q.done {
			q.cond.wait()
		}
		if q.tasks.len == 0 && q.done {
			q.mu.unlock()
			return
		}
		task := q.tasks.pop()
		q.active++
		q.mu.unlock()

		subdirs.clear()
		$if linux {
			scan_summary_dir_linux(task.full_path, task.rel_path, task.top_dir, self_dir,
				self_name, rules, collect_ext, mut buffer, mut out_summary, mut subdirs)
		} $else {
			scan_summary_dir_generic(task.full_path, task.rel_path, task.top_dir, self_path,
				rules, collect_ext, mut buffer, mut out_summary, mut subdirs)
		}

		q.mu.lock()
		if subdirs.len > 0 {
			q.tasks << subdirs
			q.cond.broadcast()
		}
		q.active--
		if q.tasks.len == 0 && q.active == 0 {
			q.done = true
			q.cond.broadcast()
		}
		q.mu.unlock()
	}
}

pub fn scan_project_summary(root string, collect_ext bool) !ProjectSummary {
	if !os.exists(root) || !os.is_dir(root) {
		return error('invalid root')
	}

	abs_path := os.abs_path(root)
	self_path := os.abs_path(os.executable())
	self_dir := os.dir(self_path)
	self_name := os.base(self_path)
	rules := load_ignore_rules(abs_path)

	mut final_summary := ProjectSummary{
		root: abs_path
		name: os.base(abs_path)
	}

	// Pre-walk up to 16 directories (BFS) on the main thread.
	// Tiny/small projects finish without spawning any worker threads.
	mut queue := [DirTask{
		full_path: abs_path
		rel_path:  ''
		top_dir:   ''
	}]
	mut head := 0
	prewalk_limit := 16
	mut buffer := []u8{len: 32768}
	mut subdirs := []DirTask{cap: 32}

	for head < queue.len && head < prewalk_limit {
		task := queue[head]
		head++
		subdirs.clear()
		$if linux {
			scan_summary_dir_linux(task.full_path, task.rel_path, task.top_dir, self_dir,
				self_name, rules, collect_ext, mut buffer, mut final_summary, mut subdirs)
		} $else {
			scan_summary_dir_generic(task.full_path, task.rel_path, task.top_dir, self_path,
				rules, collect_ext, mut buffer, mut final_summary, mut subdirs)
		}
		if subdirs.len > 0 {
			queue << subdirs
		}
	}

	// Everything fit within the pre-walk: done with zero thread overhead.
	if head >= queue.len {
		return final_summary
	}

	mut n_workers := runtime.nr_cpus()
	if n_workers < 1 {
		n_workers = 1
	} else if n_workers > 8 {
		n_workers = 8
	}

	// Single-core machine: finish on the main thread using the existing buffer.
	if n_workers == 1 {
		for head < queue.len {
			task := queue[head]
			head++
			subdirs.clear()
			$if linux {
				scan_summary_dir_linux(task.full_path, task.rel_path, task.top_dir, self_dir,
					self_name, rules, collect_ext, mut buffer, mut final_summary, mut subdirs)
			} $else {
				scan_summary_dir_generic(task.full_path, task.rel_path, task.top_dir, self_path,
					rules, collect_ext, mut buffer, mut final_summary, mut subdirs)
			}
			if subdirs.len > 0 {
				queue << subdirs
			}
		}
		return final_summary
	}

	mut q := &DirWorkQueue{
		tasks: queue[head..].clone()
	}
	q.cond = sync.new_cond(q.mu)

	mut partials := []ProjectSummary{len: n_workers}
	mut threads := []thread{cap: n_workers}
	for i in 0 .. n_workers {
		unsafe {
			threads << spawn summary_worker(mut q, self_path, self_dir, self_name, rules, collect_ext, mut &partials[i])
		}
	}
	threads.wait()

	for p in partials {
		final_summary.merge(p)
	}

	return final_summary
}
