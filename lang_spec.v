module main

import os

pub struct LangSpec {
pub mut:
	name               string
	extensions         []string
	ignore             bool
	line_comment       string = '//'
	block_start        string = '/*'
	block_end          string = '*/'
	multiline_quotes   string = '"'
	package_prefix     string
	import_prefixes    []string
	import_quoted      []string
	import_angle       []string
	import_trim_after  string
	export_prefixes    []string
	internal_prefixes  []string
	match_package_root bool
}

pub struct LangRegistry {
pub mut:
	by_ext  map[string]LangSpec
	ignored map[string]bool
}

pub fn (r &LangRegistry) is_ignored(ext string) bool {
	if isnil(r) || r.ignored.len == 0 {
		return false
	}
	return ext in r.ignored
}

pub fn (r &LangRegistry) find_by_ext(ext string) ?&LangSpec {
	if isnil(r) || r.by_ext.len == 0 {
		return none
	}
	if ext in r.by_ext {
		return unsafe { &r.by_ext[ext] }
	}
	return none
}

pub fn load_lang_registry(project_root string) LangRegistry {
	mut reg := LangRegistry{}

	// Bundled presets next to atlas executable
	exe_langs_dir := os.join_path(os.dir(os.abs_path(os.executable())), 'langs')
	load_lang_dir_if_valid(exe_langs_dir, 'global', mut reg)

	if global_dir := global_langs_dirs() {
		load_lang_dir_if_valid(global_dir, 'global', mut reg)
	}

	root := project_root.trim_space()
	if root.len > 0 {
		abs_root := if os.is_abs_path(root) {
			os.norm_path(root)
		} else {
			os.norm_path(os.join_path(os.getwd(), root))
		}
		local_dir := os.join_path(abs_root, '.atlas', 'langs')
		load_lang_dir_if_valid(local_dir, 'per-project', mut reg)
	}

	return reg
}

fn load_lang_dir(dir string, mut reg LangRegistry) {
	entries := os.ls(dir) or { return }
	for entry in entries {
		if !entry.ends_with('.atlas') {
			continue
		}
		content := os.read_file(os.join_path(dir, entry)) or { continue }
		spec := parse_lang_spec(content)
		for ext in spec.extensions {
			if spec.ignore {
				reg.ignored[ext] = true
				reg.by_ext.delete(ext)
			} else {
				reg.ignored.delete(ext)
				reg.by_ext[ext] = spec
			}
		}
	}
}

pub fn parse_lang_spec(content string) LangSpec {
	mut spec := LangSpec{}

	for raw_line in content.split_into_lines() {
		line := raw_line.trim_space()
		if line.len == 0 || line.starts_with('#') || line.starts_with(';') {
			continue
		}

		eq := line.index_u8(`=`)
		if eq <= 0 {
			continue
		}

		key := line[..eq].trim_space().to_lower()
		val := line[eq + 1..].trim_space()

		match key {
			'name' {
				spec.name = val
			}
			'extensions' {
				for part in val.split(',') {
					mut ext := part.trim_space()
					if ext.len == 0 {
						continue
					}
					if !ext.starts_with('.') {
						ext = '.${ext}'
					}
					spec.extensions << ext
				}
			}
			'ignore' {
				spec.ignore = val == 'true' || val == '1' || val == 'yes'
			}
			'line_comment' {
				spec.line_comment = val
			}
			'block_comment' {
				parts := val.split(' ').filter(it.len > 0)
				if parts.len >= 2 {
					spec.block_start = parts[0]
					spec.block_end = parts[1]
				} else if val.len == 0 || val == 'none' {
					spec.block_start = ''
					spec.block_end = ''
				}
			}
			'multiline_quotes' {
				spec.multiline_quotes = if val == 'none' { '' } else { val }
			}
			'package_prefix' {
				spec.package_prefix = val
			}
			'import_prefix', 'import_prefixes' {
				spec.import_prefixes << split_csv_rules(val)
			}
			'import_quoted_prefix' {
				spec.import_quoted << split_csv_rules(val)
			}
			'import_angle_prefix' {
				spec.import_angle << split_csv_rules(val)
			}
			'import_trim_after' {
				spec.import_trim_after = val
			}
			'export_prefixes' {
				spec.export_prefixes << split_csv_rules(val)
			}
			'internal_prefixes' {
				spec.internal_prefixes << split_csv_rules(val)
			}
			'match_package_root' {
				spec.match_package_root = val == 'true' || val == '1' || val == 'yes'
			}
			else {}
		}
	}

	return spec
}

fn split_csv_rules(val string) []string {
	mut out := []string{}
	for part in val.split(',') {
		trimmed := part.trim_space()
		if trimmed.len > 0 {
			out << trimmed
		}
	}
	return out
}

fn parse_custom_lang_line(line string, spec &LangSpec, mut st ParseFileState) {
	if spec.package_prefix.len > 0 && line.starts_with(spec.package_prefix) {
		after := line[spec.package_prefix.len..]
		if after.len > 0 && (after[0] == ` ` || after[0] == `\t`) {
			pkg := after.trim_space().trim_right(';').trim_space()
			if pkg.len > 0 {
				st.raw_deps.module_name = pkg
			}
			return
		}
	}

	for qpref in spec.import_quoted {
		if line.starts_with(qpref) {
			rest := line[qpref.len..]
			end := rest.index_u8(`"`)
			if end > 0 {
				st.raw_deps.imports << RawImport{
					raw: 'quoted:${rest[..end]}'
				}
			}
			return
		}
	}

	for apref in spec.import_angle {
		if line.starts_with(apref) {
			rest := line[apref.len..]
			end := rest.index_u8(`>`)
			if end > 0 {
				st.raw_deps.imports << RawImport{
					raw: 'angle:${rest[..end]}'
				}
			}
			return
		}
	}

	for ipref in spec.import_prefixes {
		if line.starts_with(ipref) {
			after := line[ipref.len..]
			if after.len > 0 && (after[0] == ` ` || after[0] == `\t` || after[0] == `'` || after[0] == `"`) {
				mut raw := extract_quoted_literal(after)
				if raw.len == 0 {
					mut cleaned := after.trim_space().trim_right(';')
					if spec.import_trim_after.len > 0 {
						if idx := cleaned.index(spec.import_trim_after) {
							cleaned = cleaned[..idx].trim_space()
						}
					}
					raw = cleaned.all_before(' ').trim_space()
				}
				if raw.len > 0 {
					st.raw_deps.imports << RawImport{
						raw: raw
					}
				}
				return
			}
		}
	}

	for epref in spec.export_prefixes {
		if line.starts_with(epref) {
			after := line[epref.len..]
			if after.len > 0 && (after[0] == ` ` || after[0] == `\t`) {
				record_export_ident(after.trim_space(), mut st)
				return
			}
		}
	}
}

fn envs_abs_dir(key string) ?string {
	val := os.getenv(key).trim_space()
	if val.len == 0 || !os.is_abs_path(val) {
		return none
	}
	return os.norm_path(val)
}

fn global_langs_dirs() ?string {
	if xdg := envs_abs_dir('XDG_CONFIG_HOME') {
		return os.join_path(xdg, 'atlas', 'langs')
	}

	$if windows {
		if appdata := envs_abs_dir('APPDATA') {
			return os.join_path(appdata, 'atlas', 'langs')
		}
	} $else $if macos {
		home := os.home_dir().trim_space()
		if home.len > 0 {
			return os.norm_path(os.join_path(home, 'Library', 'Application Support', 'atlas', 'langs'))
		}
		return none
	}

	home := os.home_dir().trim_space()
	if home.len > 0 {
		return os.norm_path(os.join_path(home, '.config', 'atlas', 'langs'))
	}

	return none
}

fn load_lang_dir_if_valid(dir string, scope string, mut lang LangRegistry) {
	if !os.exists(dir) {
		return
	}
	if !os.is_dir(dir) {
		eprintln('warning: ${scope} language path is not a directory: ${dir}')
		return
	}
	load_lang_dir(dir, mut lang)
}
