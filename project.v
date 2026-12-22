module main

pub struct Project {
pub mut:
	root        string
	name        string
	files       []FileInfo
	directories []string
}

pub struct FileInfo {
pub:
	path      string
	extension string
	size      i64
	lines     int
}

pub struct DirStat {
pub:
	name string
pub mut:
	files int
	size  i64
	lines int
}

pub struct ProjectSummary {
pub mut:
	root            string
	name            string
	files           int
	directories     int
	size            i64
	lines           int
	languages       map[string]int
	file_types      map[string]int
	dir_stats       map[string]DirStat
	extension_stats map[string]ExtensionStat
}

fn (mut dst ProjectSummary) merge(src ProjectSummary) {
	dst.files += src.files
	dst.directories += src.directories
	dst.size += src.size
	dst.lines += src.lines

	for lang, count in src.languages {
		dst.languages[lang] += count
	}

	for cat, count in src.file_types {
		dst.file_types[cat] += count
	}

	for dir_name, st in src.dir_stats {
		if dir_name in dst.dir_stats {
			mut existing := dst.dir_stats[dir_name]
			existing.files += st.files
			existing.size += st.size
			existing.lines += st.lines
			dst.dir_stats[dir_name] = existing
		} else {
			dst.dir_stats[dir_name] = st
		}
	}

	for ext, st in src.extension_stats {
		if ext in dst.extension_stats {
			mut existing := dst.extension_stats[ext]
			existing.files += st.files
			existing.size += st.size
			existing.lines += st.lines
			dst.extension_stats[ext] = existing
		} else {
			dst.extension_stats[ext] = st
		}
	}
}
