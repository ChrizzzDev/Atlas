module main

pub struct ExtensionStat {
pub:
	extension string
mut:
	files int
	lines int
	size  i64
}

fn sort_extension_stats(mut stats []ExtensionStat) {
	stats.sort_with_compare(fn (a &ExtensionStat, b &ExtensionStat) int {
		if a.files != b.files {
			return if a.files > b.files { -1 } else { 1 }
		}

		return if a.extension < b.extension {
			-1
		} else if a.extension > b.extension {
			1
		} else {
			0
		}
	})
}
