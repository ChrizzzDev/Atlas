module main

import term
import json2
import strconv
import os

struct Info {
	label string
	value string
}

struct JsonOutput {
	project     string
	root        string
	files       int
	directories int
	size        i64
	lines       int
	languages   []LanguageStats
	file_types  map[string]int
}

pub struct DepsOutputOptions {
pub:
	format        string
	only_internal bool
	only_external bool
	show_files    bool
	show_exports  bool
}

struct JsonDependency {
	raw    string
	target string
	kind   string
}

struct JsonFileDeps {
	path        string
	language    string
	module_name string
	imports     []JsonDependency
	exports     []string
}

struct JsonDepsOutput {
	project          string
	root             string
	total_files      int
	analyzed_files   int
	total_imports    int
	internal_imports int
	external_imports int
	total_exports    int
	top_external     []DepCount
	top_internal     []DepCount
	files            []JsonFileDeps
}

pub fn output_deps(report DepsReport, opts DepsOutputOptions) {
	match opts.format {
		'', 'human' {
			print_header()
			human_deps_output(report, opts)
		}
		'json' {
			json_deps_output(report, opts)
		}
		else {
			println("Unknown output format: '${opts.format}'")
		}
	}
}

fn human_deps_output(report DepsReport, opts DepsOutputOptions) {
	print_info([
		Info{ label: 'Project', value: report.project }
		Info{ label: 'Root', value: report.root }
		Info{ label: 'Files', value: strconv.format_thousands(report.total_files, ' ') }
		Info{ label: 'Analyzed', value: strconv.format_thousands(report.analyzed_files, ' ') }
		Info{ label: 'Imports', value: strconv.format_thousands(report.total_imports, ' ') }
		Info{ label: 'Internal', value: strconv.format_thousands(report.internal_imports, ' ') }
		Info{ label: 'External', value: strconv.format_thousands(report.external_imports, ' ') }
		Info{ label: 'Exports', value: strconv.format_thousands(report.total_exports, ' ') }
	])

	if !opts.only_internal && report.top_external.len > 0 {
		println('')
		println(term.bold('External Dependencies'))
		print_dep_counts(report.top_external, 'file')
	}

	if !opts.only_external && report.top_internal.len > 0 {
		println('')
		println(term.bold('Most Imported Internal'))
		print_dep_counts(report.top_internal, 'file')
	}

	if !opts.only_internal && !opts.only_external && report.top_fan_out.len > 0 {
		println('')
		println(term.bold('Highest Fan-Out Files'))
		print_dep_counts(report.top_fan_out, 'import')
	}

	if opts.show_files {
		println('')
		println(term.bold('Files'))
		for f in report.files {
			mut filtered := []Dependency{}
			for imp in f.imports {
				if opts.only_internal && imp.kind != .internal {
					continue
				}
				if opts.only_external && imp.kind != .external {
					continue
				}
				filtered << imp
			}
			if filtered.len == 0 && (!opts.show_exports || f.exports.len == 0) {
				continue
			}

			println('  ${term.bold(f.path)} ${term.gray('(' + f.language + ')')}')
			for imp in filtered {
				tag := if imp.kind == .internal {
					term.green('internal')
				} else {
					term.yellow('external')
				}
				println('    -> ${imp.target} [${tag}]')
			}
			if opts.show_exports && f.exports.len > 0 {
				println('    exports: ${f.exports.join(', ')}')
			}
		}
	}
}

fn print_dep_counts(items []DepCount, unit string) {
	mut width := 0
	for item in items {
		if item.name.len > width {
			width = item.name.len
		}
	}
	for item in items {
		padding := ' '.repeat(width - item.name.len + 2)
		suffix := if item.count == 1 { unit } else { '${unit}s' }
		println('  ${item.name}${padding}${strconv.format_thousands(item.count, ' ')} ${suffix}')
	}
}

fn json_deps_output(report DepsReport, opts DepsOutputOptions) {
	mut json_files := []JsonFileDeps{cap: report.files.len}
	for f in report.files {
		mut imps := []JsonDependency{cap: f.imports.len}
		for imp in f.imports {
			if opts.only_internal && imp.kind != .internal {
				continue
			}
			if opts.only_external && imp.kind != .external {
				continue
			}
			imps << JsonDependency{
				raw:    imp.raw
				target: imp.target
				kind:   if imp.kind == .internal { 'internal' } else { 'external' }
			}
		}
		json_files << JsonFileDeps{
			path:        f.path
			language:    f.language
			module_name: f.module_name
			imports:     imps
			exports:     if opts.show_exports { f.exports } else { []string{} }
		}
	}

	println(json2.encode(&JsonDepsOutput{
		project:          report.project
		root:             report.root
		total_files:      report.total_files
		analyzed_files:   report.analyzed_files
		total_imports:    report.total_imports
		internal_imports: report.internal_imports
		external_imports: report.external_imports
		total_exports:    report.total_exports
		top_external:     report.top_external
		top_internal:     report.top_internal
		files:            json_files
	},
		escape_unicode: true
	))
}

pub fn output(project Project, format string, stats []ExtensionStat, show_extensions bool) {
	match format {
		'', 'human' {
			print_header()
			human_readable_output(project, stats, show_extensions)
		}
		'json' {
			json_output(project)
		}
		else {
			println("Unknown output format: '${format}'")
		}
	}
}

fn print_header() {
	println(term.bold(term.bright_blue('ATLAS 🗺️')))
	println(term.gray('${'─':20r}'))
}

fn human_readable_output(project Project, stats []ExtensionStat, show_extensions bool) {
	mut project_size := i64(0)
	mut loc := 0
	mut used_languages := map[string]int{}

	for file in project.files {
		project_size += file.size
		loc += file.lines

		language := language_from_extension(file.extension)
		used_languages[language.name]++
	}

	print_info([
		Info{ label: 'Project', value: project.name }
		Info{ label: 'Root', value: project.root }
		Info{ label: 'Files', value: strconv.format_thousands(project.files.len, ' ') }
		Info{ label: 'Directories', value: strconv.format_thousands(project.directories.len, ' ') }
		Info{ label: 'Size', value: format_size(project_size) }
		Info{ label: 'Lines', value: strconv.format_thousands(loc, ' ') }
	])

	// Languages
	println('')
	println(term.bold('Languages'))

	if project.files.len <= 0 {
		println(term.warn_message('    ! No recognized files'))
	} else {
		langs := get_language_stats(used_languages, project.files.len)
		print_languages(langs)
	}

	// File Types
	file_type_dist := get_file_type_distribution(project)
	print_file_type_distribution(file_type_dist, project.files.len)

	// Directory Structure
	print_directory_summary(project)

	// Extensions
	if show_extensions {
		println('')
		println(term.bold('Extensions'))

		if stats.len > 0 {
			print_extensions(stats)
		}
	}
}

fn json_output(project Project) {
	mut project_size := i64(0)
	mut loc := 0
	mut used_languages := map[string]int{}

	for file in project.files {
		project_size += file.size
		loc += file.lines

		language := language_from_extension(file.extension)
		used_languages[language.name]++
	}

	file_type_dist := get_file_type_distribution(project)

	println(json2.encode(&JsonOutput{
		project:     project.name
		root:        project.root
		files:       project.files.len
		directories: project.directories.len
		size:        project_size
		lines:       loc
		languages:   get_language_stats(used_languages, project.files.len)
		file_types:  file_type_dist
	},
		escape_unicode: true
	))
}

fn print_info(items []Info) {
	mut width := 0

	for item in items {
		if item.label.len > width {
			width = item.label.len
		}
	}

	for item in items {
		padding := ' '.repeat(width - item.label.len + 2)
		println('${term.bold(item.label)}${padding}${item.value}')
	}
}

fn print_languages(stats []LanguageStats) {
	mut width := 0

	for lang in stats {
		if lang.name.len > width {
			width = lang.name.len
		}
	}

	for lang in stats {
		padding := ' '.repeat(width - lang.name.len + 2)
		files := if lang.files == 1 { 'file' } else { 'files' }

		println('  ${lang.name}${padding}${strconv.format_thousands(lang.files, ' ')} ${files} (${lang.percent:.2f}%)')
	}
}

fn print_extensions(stats []ExtensionStat) {
	mut width := 0

	for stat in stats {
		extension := if stat.extension == '' { '[no extension]' } else { stat.extension }
		if extension.len > width {
			width = extension.len
		}
	}

	for stat in stats {
		extension := if stat.extension == '' { '[no extension]' } else { stat.extension }
		padding := ' '.repeat(width - extension.len + 2)
		files := if stat.files == 1 { 'file' } else { 'files' }

		println('  ${extension}${padding}${strconv.format_thousands(stat.files, ' ')} ${files}')
	}
}

fn print_directory_summary(project Project) {
	if project.directories.len == 0 {
		return
	}

	mut dir_stats := map[string]DirStat{}

	for file in project.files {
		top_dir := top_level_directory(file.path)
		if top_dir == '' {
			continue
		}
		mut stat := dir_stats[top_dir] or { DirStat{ name: top_dir } }
		stat.files++
		stat.size += file.size
		stat.lines += file.lines
		dir_stats[top_dir] = stat
	}

	for dir in project.directories {
		top_dir := top_level_directory(dir)
		if top_dir == '' {
			continue
		}
		mut stat := dir_stats[top_dir] or { DirStat{ name: top_dir } }
		dir_stats[top_dir] = stat
	}

	mut sorted_dirs := []DirStat{}
	for _, stat in dir_stats {
		sorted_dirs << stat
	}

	sorted_dirs.sort_with_compare(fn (a &DirStat, b &DirStat) int {
		if a.files != b.files {
			return b.files - a.files
		}
		return if a.name < b.name { -1 } else { 1 }
	})

	println('')
	println(term.bold('Directories'))

	mut width := 0
	for d in sorted_dirs {
		if d.name.len > width {
			width = d.name.len
		}
	}

	for d in sorted_dirs {
		if d.files == 0 && d.name != '.' {
			continue
		}
		padding := ' '.repeat(width - d.name.len + 2)
		size_str := format_size(d.size)
		println('  ${d.name}${padding}${strconv.format_thousands(d.files, ' ')} files  ${size_str}  ${d.lines} lines')
	}
}

fn top_level_directory(path string) string {
	separator := path.index_u8(os.path_separator[0])
	if separator == -1 {
		return ''
	}
	return path[..separator]
}

pub fn output_summary(summary ProjectSummary, format string, show_extensions bool) {
	match format {
		'', 'human' {
			print_header()
			human_readable_summary(summary, show_extensions)
		}
		'json' {
			json_summary_output(summary)
		}
		else {
			println("Unknown output format: '${format}'")
		}
	}
}

fn human_readable_summary(summary ProjectSummary, show_extensions bool) {
	print_info([
		Info{ label: 'Project', value: summary.name }
		Info{ label: 'Root', value: summary.root }
		Info{ label: 'Files', value: strconv.format_thousands(summary.files, ' ') }
		Info{ label: 'Directories', value: strconv.format_thousands(summary.directories, ' ') }
		Info{ label: 'Size', value: format_size(summary.size) }
		Info{ label: 'Lines', value: strconv.format_thousands(summary.lines, ' ') }
	])

	println('')
	println(term.bold('Languages'))
	if summary.files <= 0 {
		println(term.warn_message('    ! No recognized files'))
	} else {
		langs := get_language_stats(summary.languages, summary.files)
		print_languages(langs)
	}

	print_file_type_distribution(summary.file_types, summary.files)
	print_dir_stats_map(summary.dir_stats)

	if show_extensions {
		println('')
		println(term.bold('Extensions'))
		if summary.extension_stats.len > 0 {
			mut stats := []ExtensionStat{cap: summary.extension_stats.len}
			for _, st in summary.extension_stats {
				stats << st
			}
			sort_extension_stats(mut stats)
			print_extensions(stats)
		}
	}
}

fn json_summary_output(summary ProjectSummary) {
	println(json2.encode(&JsonOutput{
		project:     summary.name
		root:        summary.root
		files:       summary.files
		directories: summary.directories
		size:        summary.size
		lines:       summary.lines
		languages:   get_language_stats(summary.languages, summary.files)
		file_types:  summary.file_types
	},
		escape_unicode: true
	))
}

fn print_dir_stats_map(dir_stats map[string]DirStat) {
	if dir_stats.len == 0 {
		return
	}

	mut sorted_dirs := []DirStat{cap: dir_stats.len}
	for _, stat in dir_stats {
		if stat.files == 0 && stat.name != '.' {
			continue
		}
		sorted_dirs << stat
	}
	if sorted_dirs.len == 0 {
		return
	}

	sorted_dirs.sort_with_compare(fn (a &DirStat, b &DirStat) int {
		if a.files != b.files {
			return if a.files > b.files { -1 } else { 1 }
		}
		return if a.name < b.name {
			-1
		} else if a.name > b.name {
			1
		} else {
			0
		}
	})

	println('')
	println(term.bold('Directories'))

	mut width := 0
	for d in sorted_dirs {
		if d.name.len > width {
			width = d.name.len
		}
	}

	for d in sorted_dirs {
		padding := ' '.repeat(width - d.name.len + 2)
		size_str := format_size(d.size)
		println('  ${d.name}${padding}${strconv.format_thousands(d.files, ' ')} files  ${size_str}  ${d.lines} lines')
	}
}
