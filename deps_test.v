module main

import os

fn test_deps_chunk_boundary_splitting() {
	mut analyzer := new_dependency_analyzer()
	analyzer.start_file('src/index.ts', '.ts')

	// Split an import statement right in the middle across two chunks
	analyzer.consume_chunk('import { Client } fr'.bytes())
	analyzer.consume_chunk("om './client'\nexport function run() {}\n".bytes())
	analyzer.finish_file(FileInfo{ path: 'src/index.ts', extension: '.ts' })

	assert analyzer.collected.len == 1
	assert analyzer.collected[0].imports.len == 1
	assert analyzer.collected[0].imports[0].raw == './client'
	assert 'run' in analyzer.collected[0].exports
}

fn test_deps_ignores_comments_and_strings() {
	mut analyzer := new_dependency_analyzer()
	analyzer.start_file('src/main.ts', '.ts')
	src := "
// import fake from 'commented'
/*
import also_fake from 'block-comment'
*/
const url = 'https://example.com // not a comment'
import realPkg from 'lodash'
export const version = '1.0'
"
	analyzer.consume_chunk(src.bytes())
	analyzer.finish_file(FileInfo{ path: 'src/main.ts', extension: '.ts' })

	assert analyzer.collected.len == 1
	assert analyzer.collected[0].imports.len == 1
	assert analyzer.collected[0].imports[0].raw == 'lodash'
	assert 'version' in analyzer.collected[0].exports
}

fn test_deps_internal_vs_external_resolution() {
	root := os.join_path(os.temp_dir(), 'atlas-deps-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'src'), os.MkdirParams{}) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	os.write_file(os.join_path(root, 'src', 'utils.ts'), 'export function helper() {}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'app.ts'), "import { helper } from './utils'\nimport express from 'express'\nexport class App {}\n") or {
		panic(err)
	}

	report := analyze_dependencies(root) or { panic(err) }
	assert report.analyzed_files == 2
	assert report.internal_imports == 1
	assert report.external_imports == 1
	assert report.total_exports == 2

	matches := report.files.filter(it.path == 'src/app.ts')
	assert matches.len == 1
	app_file := matches[0]
	assert app_file.imports.any(it.kind == .internal && it.target == 'src/utils.ts'), 'imports=${app_file.imports} files=${report.files.map(it.path)}'
	assert app_file.imports.any(it.kind == .external && it.target == 'express')
	assert 'App' in app_file.exports
}

fn test_deps_root_level_file_without_slash() {
	root := os.join_path(os.temp_dir(), 'atlas-deps-root-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root, os.MkdirParams{}) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	os.write_file(os.join_path(root, 'main.v'), 'module main\nimport os\npub fn run() {}\n') or {
		panic(err)
	}

	report := analyze_dependencies(root) or { panic(err) }
	assert report.analyzed_files == 1
	assert report.files.len == 1
	assert report.files[0].path == 'main.v'
	assert report.files[0].imports.any(it.kind == .external && it.target == 'os')
	assert 'run' in report.files[0].exports
}

fn test_deps_skips_multiline_v_strings_and_python_docstrings() {
	mut v_analyzer := new_dependency_analyzer()
	v_analyzer.start_file('sample.v', '.v')
	v_src := 'module main\nimport os\nconst fixture = "\nimport fake_dep\npub fn fake_export() {}\n"\npub fn real_export() {}\n'
	v_analyzer.consume_chunk(v_src.bytes())
	v_analyzer.finish_file(FileInfo{})

	assert v_analyzer.collected.len == 1
	assert v_analyzer.collected[0].imports.len == 1
	assert v_analyzer.collected[0].imports[0].raw == 'os'
	assert v_analyzer.collected[0].exports == ['real_export']

	mut py_analyzer := new_dependency_analyzer()
	py_analyzer.start_file('sample.py', '.py')
	py_src := 'import sys\n"""\nExample:\nimport fake_py_dep\ndef fake_func(): pass\n"""\ndef real_func():\n    pass\n'
	py_analyzer.consume_chunk(py_src.bytes())
	py_analyzer.finish_file(FileInfo{})

	assert py_analyzer.collected.len == 1
	assert py_analyzer.collected[0].imports.len == 1
	assert py_analyzer.collected[0].imports[0].raw == 'sys'
	assert py_analyzer.collected[0].exports == ['real_func']
}

fn test_deps_custom_atlas_language_spec_and_ignore() {
	root := os.join_path(os.temp_dir(), 'atlas-custom-lang-${os.getpid()}')
	os.rmdir_all(root) or {}
	langs_dir := os.join_path(root, '.atlas', 'langs')
	os.mkdir_all(os.join_path(root, 'src'), os.MkdirParams{}) or { panic(err) }
	os.mkdir_all(langs_dir, os.MkdirParams{}) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	os.write_file(os.join_path(langs_dir, 'kotlin.atlas'), '
name = Kotlin
extensions = .kt
line_comment = //
block_comment = /* */
multiline_quotes = "
package_prefix = package
import_prefix = import
match_package_root = true
export_prefixes = class, fun
') or {
		panic(err)
	}
	os.write_file(os.join_path(langs_dir, 'ignore_py.atlas'), 'extensions = .py\nignore = true\n') or {
		panic(err)
	}

	os.write_file(os.join_path(root, 'src', 'App.kt'), 'package com.demo.app\nimport com.demo.core.Service\nimport kotlin.math.max\nclass App {}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'Core.kt'), 'package com.demo.core\nclass Service {}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'ignored.py'), 'import os\n') or { panic(err) }

	report := analyze_dependencies_with_options(root, DepsAnalyzeOptions{}) or { panic(err) }
	assert report.analyzed_files == 2
	assert report.internal_imports == 1
	assert report.external_imports == 1
	assert report.total_exports == 2
}

fn test_deps_c_cpp_java_csharp() {
	root := os.join_path(os.temp_dir(), 'atlas-deps-extra-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'src'), os.MkdirParams{}) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	os.write_file(os.join_path(root, 'src', 'util.h'), 'struct Helper {\n\tint x;\n};\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'main.c'), '#include <stdio.h>\n#include "util.h"\nint main() { return 0; }\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'Service.java'), 'package com.acme.core;\npublic class Service {}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'App.java'), 'package com.acme.app;\nimport java.util.List;\nimport com.acme.core.Service;\npublic class App {}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'Repo.cs'), 'namespace Acme.Data;\npublic class Repo {}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'Controller.cs'), 'using System;\nusing Acme.Data;\npublic class Controller { void Run() { using (var x = null) {} } }\n') or {
		panic(err)
	}

	report := analyze_dependencies_with_options(root, DepsAnalyzeOptions{}) or { panic(err) }
	assert report.analyzed_files == 6
	assert report.internal_imports == 3 // util.h, com.acme.core.Service, Acme.Data
	assert report.external_imports == 3 // stdio.h, java.util.List, System
	assert report.total_exports == 5 // Helper, Service, App, Repo, Controller
}
