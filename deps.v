module main

import os
import runtime
import sync

pub enum DependencyKind {
	internal
	external
}

pub struct RawImport {
pub:
	raw         string
	is_reexport bool
}

pub struct RawFileDeps {
pub mut:
	path         string
	extension    string
	module_name  string
	imports      []RawImport
	exports      []string
	export_count int
}

pub struct Dependency {
pub:
	raw    string
	target string
	kind   DependencyKind
}

pub struct FileDependencies {
pub:
	path        string
	language    string
	module_name string
	imports     []Dependency
	exports     []string
}

pub struct DepCount {
pub:
	name  string
	count int
}

pub struct DepsReport {
pub:
	project          string
	root             string
	total_files      int
	analyzed_files   int
	total_imports    int
	internal_imports int
	external_imports int
	total_exports    int
	files            []FileDependencies
	top_external     []DepCount
	top_internal     []DepCount
	top_fan_out      []DepCount
}

struct ParseFileState {
mut:
	active                 bool
	collect_export_names   bool
	extension              string
	path                   string
	line_carry             []u8
	in_block_comment       bool
	in_string_quote        u8
	in_raw_string          bool
	py_triple_quote        u8
	in_go_import_block     bool
	in_js_multiline_import bool
	js_multiline_reexport  bool
	is_c_header            bool
	lang_spec              &LangSpec = unsafe { nil }
	raw_deps               RawFileDeps
}

pub struct DependencyAnalyzer {
pub mut:
	collected            []RawFileDeps
	collect_export_names bool          = true
	registry             &LangRegistry = unsafe { nil }
mut:
	current ParseFileState
}

pub struct DepsAnalyzeOptions {
pub:
	collect_exports bool = true
	keep_files      bool = true
}

struct DepsWorkerResult {
mut:
	files       []FileInfo
	directories []string
	analyzer    DependencyAnalyzer
}

pub fn new_dependency_analyzer() DependencyAnalyzer {
	return new_dependency_analyzer_with_registry(true, &LangRegistry{})
}

pub fn new_dependency_analyzer_with_options(collect_exports bool) DependencyAnalyzer {
	return new_dependency_analyzer_with_registry(collect_exports, &LangRegistry{})
}

pub fn new_dependency_analyzer_with_registry(collect_exports bool, registry &LangRegistry) DependencyAnalyzer {
	return DependencyAnalyzer{
		collected:            []RawFileDeps{cap: 128}
		collect_export_names: collect_exports
		registry:             unsafe { registry }
		current:              ParseFileState{
			collect_export_names: collect_exports
			line_carry:           []u8{cap: 512}
		}
	}
}

@[inline]
fn canonical_deps_ext(ext string) string {
	return match ext {
		'.v' { '.v' }
		'.ts' { '.ts' }
		'.tsx' { '.tsx' }
		'.js' { '.js' }
		'.jsx' { '.jsx' }
		'.mjs' { '.mjs' }
		'.cjs' { '.cjs' }
		'.go' { '.go' }
		'.py' { '.py' }
		'.rs' { '.rs' }
		'.c' { '.c' }
		'.h' { '.h' }
		'.cpp' { '.cpp' }
		'.cc' { '.cc' }
		'.cxx' { '.cxx' }
		'.hpp' { '.hpp' }
		'.hh' { '.hh' }
		'.java' { '.java' }
		'.cs' { '.cs' }
		else { '' }
	}
}

fn scan_deps_file_generic(path string, rel_file string, ext string, mut buffer []u8, mut analyzer DependencyAnalyzer) bool {
	mut file := os.open(path) or { return false }
	defer { file.close() }
	analyzer.start_file(rel_file, ext)

	for {
		m := file.read(mut buffer) or {
			if err is os.Eof {
				break
			}
			analyzer.discard_file()
			return false
		}
		if m == 0 {
			break
		}
		if C.memchr(buffer.data, 0, uint(m)) != unsafe { nil } {
			analyzer.discard_file()
			return false
		}
		analyzer.consume_chunk(buffer[..m])
	}

	analyzer.finish_file(FileInfo{})
	return true
}

fn scan_deps_dir_generic(full_path string, rel_path string, self_path string, rules &IgnoreRules, mut buffer []u8, mut analyzer DependencyAnalyzer, mut out DepsWorkerResult, mut subdirs []DirTask, registry &LangRegistry) {
	entries := list_scan_entries(full_path) or { return }
	sep := os.path_separator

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
			child_rel := if rel_path.len == 0 {
				entry.name
			} else {
				'${rel_path}${sep}${entry.name}'
			}
			out.directories << child_rel
			subdirs << DirTask{
				full_path: entry_full
				rel_path:  child_rel
			}
			continue
		}

		if entry_full == self_path {
			continue
		}
		ext_view := ext_slice(entry.name)
		if rules.skip_file(rel_path, entry.name, ext_view) {
			continue
		}

		file_rel := if rel_path.len == 0 { entry.name } else { '${rel_path}${sep}${entry.name}' }
		mut active_ext := canonical_deps_ext(ext_view)
		if active_ext.len == 0 {
			if _ := registry.find_by_ext(ext_view) {
				active_ext = ext_view
			} else {
				out.files << FileInfo{ path: file_rel }
				continue
			}
		}

		if !scan_deps_file_generic(entry_full, file_rel, active_ext, mut buffer, mut analyzer) {
			continue
		}

		if registry.is_ignored(ext_view) {
			out.files << FileInfo{
				path: file_rel
			}
			continue
		}
	}
}

fn deps_worker(mut q DirWorkQueue, self_path string, self_dir string, self_name string, rules &IgnoreRules, mut out DepsWorkerResult, registry &LangRegistry) {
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
			scan_deps_dir_linux(task.full_path, task.rel_path, self_dir, self_name, rules,
				mut buffer, mut out.analyzer, mut out, mut subdirs, registry)
		} $else {
			scan_deps_dir_generic(task.full_path, task.rel_path, self_path, rules, mut buffer,
				mut out.analyzer, mut out, mut subdirs, registry)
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

pub fn analyze_dependencies(root string) !DepsReport {
	return analyze_dependencies_with_options(root, DepsAnalyzeOptions{
		collect_exports: true
		keep_files:      true
	})
}

pub fn analyze_dependencies_with_options(root string, opts DepsAnalyzeOptions) !DepsReport {
	if !os.exists(root) || !os.is_dir(root) {
		return error('invalid root')
	}

	abs_path := os.abs_path(root)
	self_path := os.abs_path(os.executable())
	self_dir := os.dir(self_path)
	self_name := os.base(self_path)
	registry := load_lang_registry(abs_path)
	rules := load_ignore_rules(abs_path)

	mut main_res := DepsWorkerResult{
		analyzer: new_dependency_analyzer_with_registry(opts.collect_exports, &registry)
	}
	mut queue := [DirTask{
		full_path: abs_path
		rel_path:  ''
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
			scan_deps_dir_linux(task.full_path, task.rel_path, self_dir, self_name, rules,
				mut buffer, mut main_res.analyzer, mut main_res, mut subdirs, &registry)
		} $else {
			scan_deps_dir_generic(task.full_path, task.rel_path, self_path, rules, mut buffer,
				mut main_res.analyzer, mut main_res, mut subdirs, &registry)
		}
		if subdirs.len > 0 {
			queue << subdirs
		}
	}

	mut project := Project{
		root:        abs_path
		name:        os.base(abs_path)
		files:       main_res.files
		directories: main_res.directories
	}
	mut collected := main_res.analyzer.collected.clone()

	if head < queue.len {
		mut n_workers := runtime.nr_cpus()
		if n_workers < 1 {
			n_workers = 1
		} else if n_workers > 8 {
			n_workers = 8
		}

		if n_workers == 1 {
			for head < queue.len {
				task := queue[head]
				head++
				subdirs.clear()
				$if linux {
					scan_deps_dir_linux(task.full_path, task.rel_path, self_dir, self_name,
						rules, mut buffer, mut main_res.analyzer, mut main_res, mut subdirs, &registry)
				} $else {
					scan_deps_dir_generic(task.full_path, task.rel_path, self_path,
						rules, mut buffer, mut main_res.analyzer, mut main_res, mut subdirs, &registry)
				}
				if subdirs.len > 0 {
					queue << subdirs
				}
			}
			project.files = main_res.files
			project.directories = main_res.directories
			collected = main_res.analyzer.collected
		} else {
			mut q := &DirWorkQueue{
				tasks: queue[head..].clone()
			}
			q.cond = sync.new_cond(q.mu)

			mut partials := []DepsWorkerResult{len: n_workers, init: DepsWorkerResult{
				analyzer: new_dependency_analyzer_with_registry(opts.collect_exports, &registry)
			}}
			mut threads := []thread{cap: n_workers}
			for i in 0 .. n_workers {
				unsafe {
					threads << spawn deps_worker(mut q, self_path, self_dir, self_name,
						rules, mut &partials[i], &registry)
				}
			}
			threads.wait()

			for p in partials {
				project.files << p.files
				project.directories << p.directories
				collected << p.analyzer.collected
			}
		}
	}

	return build_deps_report(project, collected, opts, &registry)
}

pub fn (mut a DependencyAnalyzer) start_file(path string, extension string) {
	a.current.line_carry.clear()
	a.current.in_block_comment = false
	a.current.in_string_quote = 0
	a.current.in_raw_string = false
	a.current.py_triple_quote = 0
	a.current.in_go_import_block = false
	a.current.in_js_multiline_import = false
	a.current.js_multiline_reexport = false
	a.current.lang_spec = unsafe { nil }

	if a.registry.is_ignored(extension) {
		a.current.active = false
		return
	}

	mut active_ext := canonical_deps_ext(extension)
	if active_ext.len == 0 {
		if spec := a.registry.find_by_ext(extension) {
			active_ext = extension
			a.current.lang_spec = spec
		} else {
			a.current.active = false
			return
		}
	}

	a.current.active = true
	a.current.collect_export_names = a.collect_export_names
	a.current.is_c_header = active_ext == '.h' || active_ext == '.hh' || active_ext == '.hpp'
	a.current.path = path
	a.current.extension = extension
	a.current.raw_deps = RawFileDeps{
		path:      path
		extension: active_ext
	}
}

pub fn (mut a DependencyAnalyzer) consume_chunk(chunk []u8) {
	if !a.current.active || chunk.len == 0 {
		return
	}

	base := uint(chunk.data)
	mut start := 0

	for start < chunk.len {
		hit := C.memchr(unsafe { &chunk[start] }, `\n`, uint(chunk.len - start))
		if hit == unsafe { nil } {
			break
		}
		i := int(uint(hit) - base)

		if a.current.line_carry.len > 0 {
			if i > start {
				a.current.line_carry << chunk[start..i]
			}
			line := unsafe { tos(a.current.line_carry.data, a.current.line_carry.len) }
			parse_deps_line(line, mut a.current)
			a.current.line_carry.clear()
		} else {
			line := unsafe { tos(&chunk[start], i - start) }
			parse_deps_line(line, mut a.current)
		}
		start = i + 1
	}

	if start < chunk.len {
		a.current.line_carry << chunk[start..]
	}
}

pub fn (mut a DependencyAnalyzer) finish_file(_ FileInfo) {
	if !a.current.active {
		return
	}

	if a.current.line_carry.len > 0 {
		line := unsafe { tos(a.current.line_carry.data, a.current.line_carry.len) }
		parse_deps_line(line, mut a.current)
		a.current.line_carry.clear()
	}
	a.collected << a.current.raw_deps
	a.current.active = false
}

pub fn (mut a DependencyAnalyzer) discard_file() {
	a.current.active = false
	a.current.line_carry.clear()
}
