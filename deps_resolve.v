module main

import os

struct ResolveContext {
	file_set  map[string]bool
	dir_set   map[string]bool
	go_module string
	v_module  string
}

@[inline]
fn normalize_rel_path(p string) string {
	$if windows {
		return p.replace('\\', '/')
	} $else {
		return p
	}
}

fn build_resolve_context(project Project) ResolveContext {
	mut file_set := map[string]bool{}
	mut dir_set := map[string]bool{}

	for f in project.files {
		file_set[normalize_rel_path(f.path)] = true
	}
	for d in project.directories {
		dir_set[normalize_rel_path(d)] = true
	}

	return ResolveContext{
		file_set:  file_set
		dir_set:   dir_set
		go_module: detect_go_module(project.root)
		v_module:  detect_v_module(project.root)
	}
}

fn resolve_custom_dep(src_dir string, raw string, spec &LangSpec, ctx ResolveContext, package_set map[string]bool) Dependency {
	if raw.starts_with('quoted:') {
		inc := raw[7..]
		cand := join_and_normalize(src_dir, inc)
		return Dependency{
			raw:    inc
			target: if cand in ctx.file_set { cand } else { inc }
			kind:   .internal
		}
	}

	if raw.starts_with('angle:') {
		inc := raw[6..]
		return Dependency{
			raw:    inc
			target: inc
			kind:   .external
		}
	}

	for pref in spec.internal_prefixes {
		if raw.starts_with(pref) {
			cand := join_and_normalize(src_dir, raw)
			return Dependency{
				raw:    raw
				target: cand
				kind:   .internal
			}
		}
	}

	if spec.match_package_root {
		mut pkg_prefix := raw
		dot := raw.last_index_u8(`.`)
		bslash := raw.last_index_u8(`\\`)
		sep := if bslash > dot { bslash } else { dot }
		if sep > 0 {
			pkg_prefix = raw[..sep]
		}
		if raw in package_set || pkg_prefix in package_set {
			return Dependency{
				raw:    raw
				target: raw
				kind:   .internal
			}
		}
	}

	return Dependency{
		raw:    raw
		target: raw
		kind:   .external
	}
}

fn detect_go_module(root string) string {
	content := os.read_file(os.join_path(root, 'go.mod')) or { return '' }
	for line in content.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed.starts_with('module ') {
			return trimmed[7..].trim_space()
		}
	}
	return ''
}

fn detect_v_module(root string) string {
	content := os.read_file(os.join_path(root, 'v.mod')) or { return '' }
	for line in content.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed.starts_with('name:') {
			return extract_quoted_literal(trimmed[5..])
		}
	}
	return ''
}

fn join_and_normalize(base_dir string, rel string) string {
	combined := if base_dir.len == 0 || base_dir == '.' {
		rel
	} else {
		'${base_dir}/${rel}'
	}
	mut parts := []string{}
	for seg in combined.split('/') {
		if seg == '' || seg == '.' {
			continue
		}
		if seg == '..' {
			if parts.len > 0 {
				parts.pop()
			}
			continue
		}
		parts << seg
	}
	return parts.join('/')
}

fn resolve_dependency(src_path string, ext string, raw string, ctx ResolveContext) Dependency {
	src_norm := normalize_rel_path(src_path)
	slash := src_norm.last_index_u8(`/`)
	src_dir := if slash >= 0 {
		src_norm[..slash]
	} else {
		''
	}

	match ext {
		'.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs' {
			return resolve_jsts_dep(src_dir, raw, ctx)
		}
		'.v' {
			return resolve_v_dep(raw, ctx)
		}
		'.go' {
			return resolve_go_dep(raw, ctx)
		}
		'.py' {
			return resolve_py_dep(src_dir, raw, ctx)
		}
		'.rs' {
			return resolve_rs_dep(src_dir, raw, ctx)
		}
		else {
			return Dependency{
				raw:    raw
				target: raw
				kind:   .external
			}
		}
	}
}

fn resolve_jsts_dep(src_dir string, raw string, ctx ResolveContext) Dependency {
	if !raw.starts_with('./') && !raw.starts_with('../') && raw != '.' && raw != '..' {
		// Normalize scoped vs unscoped package name (`@scope/pkg/sub` -> `@scope/pkg`, `pkg/sub` -> `pkg`).
		pkg := jsts_package_name(raw)
		return Dependency{
			raw:    raw
			target: pkg
			kind:   .external
		}
	}

	base := join_and_normalize(src_dir, raw)
	candidates := [
		base,
		'${base}.ts',
		'${base}.tsx',
		'${base}.js',
		'${base}.jsx',
		'${base}.mjs',
		'${base}.cjs',
		'${base}/index.ts',
		'${base}/index.tsx',
		'${base}/index.js',
		'${base}/index.jsx',
	]
	for cand in candidates {
		if cand in ctx.file_set {
			return Dependency{
				raw:    raw
				target: cand
				kind:   .internal
			}
		}
	}
	return Dependency{
		raw:    raw
		target: base
		kind:   .internal
	}
}

fn jsts_package_name(spec string) string {
	if spec.starts_with('@') {
		parts := spec.split('/')
		if parts.len >= 2 {
			return '${parts[0]}/${parts[1]}'
		}
		return spec
	}
	slash := spec.index_u8(`/`)
	if slash >= 0 {
		return spec[..slash]
	}
	return spec
}

fn resolve_v_dep(raw string, ctx ResolveContext) Dependency {
	mod_path := raw.replace('.', '/')
	if ctx.v_module.len > 0 && (raw == ctx.v_module || raw.starts_with('${ctx.v_module}.')) {
		sub := if raw == ctx.v_module { '.' } else { raw[ctx.v_module.len + 1..].replace('.', '/') }
		target := if sub in ctx.dir_set { sub } else { 'src/${sub}' }
		return Dependency{
			raw:    raw
			target: target
			kind:   .internal
		}
	}
	if mod_path in ctx.dir_set || 'src/${mod_path}' in ctx.dir_set {
		target := if mod_path in ctx.dir_set { mod_path } else { 'src/${mod_path}' }
		return Dependency{
			raw:    raw
			target: target
			kind:   .internal
		}
	}
	return Dependency{
		raw:    raw
		target: raw
		kind:   .external
	}
}

fn resolve_go_dep(raw string, ctx ResolveContext) Dependency {
	if ctx.go_module.len > 0 && (raw == ctx.go_module || raw.starts_with('${ctx.go_module}/')) {
		rel := if raw == ctx.go_module { '.' } else { raw[ctx.go_module.len + 1..] }
		return Dependency{
			raw:    raw
			target: rel
			kind:   .internal
		}
	}
	return Dependency{
		raw:    raw
		target: raw
		kind:   .external
	}
}

fn resolve_py_dep(src_dir string, raw string, ctx ResolveContext) Dependency {
	if raw.starts_with('.') {
		mut dots := 0
		for dots < raw.len && raw[dots] == `.` {
			dots++
		}
		mut base_dir := src_dir
		for _ in 1 .. dots {
			slash := base_dir.last_index_u8(`/`)
			if slash >= 0 {
				base_dir = base_dir[..slash]
			} else {
				base_dir = ''
			}
		}
		rest := raw[dots..].replace('.', '/')
		resolved := if rest.len > 0 { join_and_normalize(base_dir, rest) } else { base_dir }
		for cand in ['${resolved}.py', '${resolved}/__init__.py'] {
			if cand in ctx.file_set {
				return Dependency{
					raw:    raw
					target: cand
					kind:   .internal
				}
			}
		}
		return Dependency{
			raw:    raw
			target: resolved
			kind:   .internal
		}
	}

	as_path := raw.replace('.', '/')
	for cand in ['${as_path}.py', '${as_path}/__init__.py', 'src/${as_path}.py',
		'src/${as_path}/__init__.py'] {
		if cand in ctx.file_set {
			return Dependency{
				raw:    raw
				target: cand
				kind:   .internal
			}
		}
	}

	dot := raw.index_u8(`.`)
	top_pkg := if dot >= 0 { raw[..dot] } else { raw }
	if top_pkg in ctx.dir_set || 'src/${top_pkg}' in ctx.dir_set {
		return Dependency{
			raw:    raw
			target: as_path
			kind:   .internal
		}
	}
	return Dependency{
		raw:    raw
		target: top_pkg
		kind:   .external
	}
}

fn resolve_rs_dep(src_dir string, raw string, ctx ResolveContext) Dependency {
	if raw.starts_with('mod:') {
		mod_name := raw[4..]
		for cand in [join_and_normalize(src_dir, '${mod_name}.rs'),
			join_and_normalize(src_dir, '${mod_name}/mod.rs')] {
			if cand in ctx.file_set {
				return Dependency{
					raw:    raw
					target: cand
					kind:   .internal
				}
			}
		}
		return Dependency{
			raw:    raw
			target: mod_name
			kind:   .internal
		}
	}

	if raw.starts_with('crate::') || raw.starts_with('self::') || raw.starts_with('super::') {
		clean := raw.all_before('{').trim_right(':')
		return Dependency{
			raw:    raw
			target: clean
			kind:   .internal
		}
	}

	crate_name := if sep := raw.index('::') { raw[..sep] } else { raw }
	return Dependency{
		raw:    raw
		target: crate_name
		kind:   .external
	}
}

fn build_deps_report(project Project, collected []RawFileDeps, opts DepsAnalyzeOptions, registry &LangRegistry) DepsReport {
	ctx := build_resolve_context(project)

	mut package_set := map[string]bool{}
	for item in collected {
		if item.module_name.len > 0 {
			package_set[item.module_name] = true
		}
	}

	mut files := if opts.keep_files {
		[]FileDependencies{cap: collected.len}
	} else {
		[]FileDependencies{}
	}
	mut total_imports := 0
	mut internal_imports := 0
	mut external_imports := 0
	mut total_exports := 0

	mut ext_counts := map[string]int{}
	mut int_counts := map[string]int{}
	mut fan_out_counts := []DepCount{cap: collected.len}
	mut seen_targets := map[string]bool{}

	// Caches for path-independent (non-relative) module resolution.
	mut v_cache := map[string]Dependency{}
	mut go_cache := map[string]Dependency{}
	mut jsts_cache := map[string]Dependency{}
	mut py_cache := map[string]Dependency{}
	mut rs_cache := map[string]Dependency{}
	mut cpp_angle_cache := map[string]Dependency{}
	mut java_cache := map[string]Dependency{}
	mut cs_cache := map[string]Dependency{}

	for item in collected {
		mut deps := if opts.keep_files {
			[]Dependency{cap: item.imports.len}
		} else {
			[]Dependency{}
		}
		seen_targets.clear()

		for imp in item.imports {
			mut dep := Dependency{}
			match item.extension {
				'.v' {
					if cached := v_cache[imp.raw] {
						dep = cached
					} else {
						dep = resolve_v_dep(imp.raw, ctx)
						v_cache[imp.raw] = dep
					}
				}
				'.go' {
					if cached := go_cache[imp.raw] {
						dep = cached
					} else {
						dep = resolve_go_dep(imp.raw, ctx)
						go_cache[imp.raw] = dep
					}
				}
				'.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs' {
					if !imp.raw.starts_with('./') && !imp.raw.starts_with('../') && imp.raw != '.'
						&& imp.raw != '..' {
						if cached := jsts_cache[imp.raw] {
							dep = cached
						} else {
							dep = Dependency{
								raw:    imp.raw
								target: jsts_package_name(imp.raw)
								kind:   .external
							}
							jsts_cache[imp.raw] = dep
						}
					} else {
						dep = resolve_dependency(item.path, item.extension, imp.raw, ctx)
					}
				}
				'.py' {
					if !imp.raw.starts_with('.') {
						if cached := py_cache[imp.raw] {
							dep = cached
						} else {
							dep = resolve_py_dep('', imp.raw, ctx)
							py_cache[imp.raw] = dep
						}
					} else {
						dep = resolve_dependency(item.path, item.extension, imp.raw, ctx)
					}
				}
				'.rs' {
					if !imp.raw.starts_with('mod:') {
						if cached := rs_cache[imp.raw] {
							dep = cached
						} else {
							dep = resolve_rs_dep('', imp.raw, ctx)
							rs_cache[imp.raw] = dep
						}
					} else {
						dep = resolve_dependency(item.path, item.extension, imp.raw, ctx)
					}
				}
				'.c', '.h', '.cpp', '.cc', '.cxx', '.hpp', '.hh' {
					if imp.raw.starts_with('angle:') {
						if cached := cpp_angle_cache[imp.raw] {
							dep = cached
						} else {
							dep = resolve_c_cpp_dep('', imp.raw, ctx)
							cpp_angle_cache[imp.raw] = dep
						}
					} else {
						norm_path := normalize_rel_path(item.path)
						slash := norm_path.last_index_u8(`/`)
						src_dir := if slash >= 0 { norm_path[..slash] } else { '' }
						dep = resolve_c_cpp_dep(src_dir, imp.raw, ctx)
					}
				}
				'.java' {
					if cached := java_cache[imp.raw] {
						dep = cached
					} else {
						dep = resolve_java_dep(imp.raw, ctx, package_set)
						java_cache[imp.raw] = dep
					}
				}
				'.cs' {
					if cached := cs_cache[imp.raw] {
						dep = cached
					} else {
						dep = resolve_csharp_dep(imp.raw, package_set)
						cs_cache[imp.raw] = dep
					}
				}
				else {
					if spec := registry.find_by_ext(item.extension) {
						norm_path := normalize_rel_path(item.path)
						slash := norm_path.last_index_u8(`/`)
						src_dir := if slash >= 0 { norm_path[..slash] } else { '' }
						dep = resolve_custom_dep(src_dir, imp.raw, spec, ctx, package_set)
					} else {
						dep = resolve_dependency(item.path, item.extension, imp.raw, ctx)
					}
				}
			}

			if opts.keep_files {
				deps << dep
			}
			total_imports++

			dedup_key := '${int(dep.kind)}:${dep.target}'
			if dep.kind == .internal {
				internal_imports++
				if dedup_key !in seen_targets {
					int_counts[dep.target]++
					seen_targets[dedup_key] = true
				}
			} else {
				external_imports++
				if dedup_key !in seen_targets {
					ext_counts[dep.target]++
					seen_targets[dedup_key] = true
				}
			}
		}

		total_exports += item.export_count
		if item.imports.len > 0 {
			fan_out_counts << DepCount{
				name:  normalize_rel_path(item.path)
				count: item.imports.len
			}
		}

		if opts.keep_files {
			mut lang_name := language_from_extension(item.extension).name
			if spec := registry.find_by_ext(item.extension) {
				lang_name = spec.name
			}
			files << FileDependencies{
				path:        normalize_rel_path(item.path)
				language:    lang_name
				module_name: item.module_name
				imports:     deps
				exports:     item.exports
			}
		}
	}

	return DepsReport{
		project:          project.name
		root:             project.root
		total_files:      project.files.len
		analyzed_files:   collected.len
		total_imports:    total_imports
		internal_imports: internal_imports
		external_imports: external_imports
		total_exports:    total_exports
		files:            files
		top_external:     sort_dep_counts(ext_counts, 15)
		top_internal:     sort_dep_counts(int_counts, 15)
		top_fan_out:      sort_dep_count_slice(fan_out_counts, 10)
	}
}

fn sort_dep_counts(counts map[string]int, limit int) []DepCount {
	mut list := []DepCount{cap: counts.len}
	for name, count in counts {
		list << DepCount{
			name:  name
			count: count
		}
	}
	return sort_dep_count_slice(list, limit)
}

fn sort_dep_count_slice(in_list []DepCount, limit int) []DepCount {
	mut list := in_list.clone()
	list.sort_with_compare(fn (a &DepCount, b &DepCount) int {
		if a.count != b.count {
			return if a.count > b.count { -1 } else { 1 }
		}
		return if a.name < b.name {
			-1
		} else if a.name > b.name {
			1
		} else {
			0
		}
	})
	if limit > 0 && list.len > limit {
		return list[..limit]
	}
	return list
}

fn resolve_c_cpp_dep(src_dir string, raw string, ctx ResolveContext) Dependency {
	if raw.starts_with('quoted:') {
		inc := raw[7..]
		rel_cand := if inc.starts_with('.') || inc.contains('/.') {
			join_and_normalize(src_dir, inc)
		} else if src_dir.len == 0 {
			inc
		} else {
			'${src_dir}/${inc}'
		}
		for cand in [rel_cand, 'include/${inc}', 'src/${inc}', inc] {
			if cand in ctx.file_set {
				return Dependency{
					raw:    inc
					target: cand
					kind:   .internal
				}
			}
		}
		return Dependency{
			raw:    inc
			target: inc
			kind:   .internal
		}
	}
	if raw.starts_with('angle:') {
		inc := raw[6..]
		return Dependency{
			raw:    inc
			target: inc
			kind:   .external
		}
	}
	if raw.starts_with('cppmod:') {
		mod_name := raw[7..]
		return Dependency{
			raw:    mod_name
			target: mod_name
			kind:   .external
		}
	}
	return Dependency{
		raw:    raw
		target: raw
		kind:   .external
	}
}

fn resolve_java_dep(raw string, ctx ResolveContext, package_set map[string]bool) Dependency {
	// Strip trailing `.*` or static member to get package/class prefix
	clean := if raw.ends_with('.*') { raw[..raw.len - 2] } else { raw }
	if clean in package_set {
		return Dependency{
			raw:    raw
			target: raw
			kind:   .internal
		}
	}
	dot1 := clean.last_index_u8(`.`)
	if dot1 > 0 {
		parent := clean[..dot1]
		if parent in package_set {
			return Dependency{
				raw:    raw
				target: raw
				kind:   .internal
			}
		}
		dot2 := parent.last_index_u8(`.`)
		if dot2 > 0 && parent[..dot2] in package_set {
			return Dependency{
				raw:    raw
				target: raw
				kind:   .internal
			}
		}
	}

	as_path := clean.replace('.', '/')
	for cand in ['${as_path}.java', 'src/${as_path}.java', 'src/main/java/${as_path}.java'] {
		if cand in ctx.file_set {
			return Dependency{
				raw:    raw
				target: cand
				kind:   .internal
			}
		}
	}

	return Dependency{
		raw:    raw
		target: raw
		kind:   .external
	}
}

fn resolve_csharp_dep(raw string, package_set map[string]bool) Dependency {
	if raw in package_set {
		return Dependency{
			raw:    raw
			target: raw
			kind:   .internal
		}
	}
	dot := raw.last_index_u8(`.`)
	if dot > 0 && raw[..dot] in package_set {
		return Dependency{
			raw:    raw
			target: raw
			kind:   .internal
		}
	}
	return Dependency{
		raw:    raw
		target: raw
		kind:   .external
	}
}
