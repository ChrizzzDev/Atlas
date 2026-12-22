module main

pub struct Language {
pub:
	name      string
	extension string
}

const language_extensions = {
	'.v':      'V'
	'.ts':     'TypeScript'
	'.tsx':    'TypeScript'
	'.js':     'JavaScript'
	'.jsx':    'JavaScript'
	'.html':   'HTML'
	'.svelte': 'Svelte'
	'.css':    'CSS'
	'.dart':   'Dart'
	'.lua':    'Lua'
	'.ps1':    'PowerShell'
	'.zig':    'Zig'
	'.hs':     'Haskell'
	'.ml':     'OCaml'
	'.txt':    'Plain Text'
	'.go':     'Go'
	'.rs':     'Rust'
	'.java':   'Java'
	'.cs':     'C#'
	'.cpp':    'C++'
	'.cc':     'C++'
	'.cxx':    'C++'
	'.hpp':    'C++'
	'.hh':     'C++'
	'.m':      'Objective-C'
	'.mm':     'Objective-C++'
	'.c':      'C'
	'.h':      'C/C++'
	'.py':     'Python'
	'.rb':     'Ruby'
	'.php':    'PHP'
	'.kt':     'Kotlin'
	'.swift':  'Swift'
	'.sql':    'SQL'
	'.asm':    'Assembly'
	'.wasm':   'WebAssembly'
	'.f90':    'Fortran'
	'.f95':    'Fortran'
	'.f03':    'Fortran'
	'.f':      'Fortran'
	'.for':    'Fortran'
}

fn language_from_extension(ext string) Language {
	return Language{
		name:      language_extensions[ext] or { 'Other' }
		extension: ext
	}
}

fn get_language_stats(used_languages map[string]int, total_files int) []LanguageStats {
	if total_files <= 0 {
		return []
	}
	mut languages := []LanguageStats{cap: used_languages.len}

	for name, files in used_languages {
		languages << LanguageStats{
			name:    name
			files:   files
			percent: f64(files) / f64(total_files) * 100
		}
	}

	languages.sort_with_compare(fn (a &LanguageStats, b &LanguageStats) int {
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

	return languages
}
