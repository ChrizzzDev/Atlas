module main

import os
import io

pub struct TreeNode {
pub:
	name   string
	is_dir bool
pub mut:
	children []TreeNode
}

pub fn scan_project_tree(root string, max_depth int) !TreeNode {
	if !os.exists(root) || !os.is_dir(root) {
		return error('invalid root')
	}

	abs_path := os.abs_path(root)
	self_path := os.abs_path(os.executable())

	mut root_node := TreeNode{
		name:   os.base(abs_path)
		is_dir: true
	}

	rules := load_ignore_rules(abs_path)
	populate_tree_node(abs_path, '', 0, max_depth, self_path, rules, mut root_node)
	return root_node
}

fn populate_tree_node(dir_path string, rel_path string, depth int, max_depth int, self_path string, rules &IgnoreRules, mut node TreeNode) {
	if max_depth > 0 && depth >= max_depth {
		return
	}

	entries := list_scan_entries(dir_path) or { return }
	sep := os.path_separator
	mut children := []TreeNode{cap: entries.len}

	for entry in entries {
		if entry.kind == .link {
			continue
		}

		mut is_dir := entry.kind == .directory
		if entry.kind == .unknown {
			full := if dir_path.ends_with(sep) {
				'${dir_path}${entry.name}'
			} else {
				'${dir_path}${sep}${entry.name}'
			}
			$if windows {
				if os.is_link(full) {
					continue
				}
				is_dir = os.is_dir(full)
			} $else {
				metadata := os.lstat(full) or { continue }
				kind := metadata.get_filetype()
				if kind == .symbolic_link {
					continue
				}
				if kind == .directory {
					is_dir = true
				} else if kind != .regular {
					continue
				}
			}
		}

		if is_dir {
			if rules.skip_dir(rel_path, entry.name) {
				continue
			}
			children << TreeNode{
				name:   entry.name
				is_dir: true
			}
			continue
		}

		if rules.skip_file(rel_path, entry.name, ext_slice(entry.name)) {
			continue
		}
		if dir_path == os.dir(self_path) && entry.name == os.base(self_path) {
			continue
		}

		children << TreeNode{
			name:   entry.name
			is_dir: false
		}
	}

	sort_tree_children(mut children)

	if max_depth <= 0 || depth + 1 < max_depth {
		for i in 0 .. children.len {
			if children[i].is_dir {
				child_full := if dir_path.ends_with(sep) {
					'${dir_path}${children[i].name}'
				} else {
					'${dir_path}${sep}${children[i].name}'
				}
				child_rel := if rel_path.len == 0 {
					children[i].name
				} else {
					'${rel_path}/${children[i].name}'
				}
				populate_tree_node(child_full, child_rel, depth + 1, max_depth, self_path, rules, mut children[i])
			}
		}
	}

	node.children = children
}

fn render_tree(tree TreeNode, max_depth int) ! {
	mut stdout := os.stdout()
	mut writer := io.new_buffered_writer(writer: stdout, cap: 64 * 1024)!
	write_str(mut writer, tree.name)!
	write_str(mut writer, '/\n')!
	render_tree_node(&tree, '', 0, max_depth, mut writer)!
	writer.flush()!
}

@[inline]
fn write_str(mut writer io.BufferedWriter, s string) ! {
	if s.len == 0 {
		return
	}
	writer.write(unsafe { reuse_string_as_data(s) })!
}

fn render_tree_node(node &TreeNode, prefix string, depth int, max_depth int, mut writer io.BufferedWriter) ! {
	if max_depth > 0 && depth >= max_depth {
		return
	}

	for i in 0 .. node.children.len {
		child := &node.children[i]
		is_last := i == node.children.len - 1
		connector := if is_last { '└── ' } else { '├── ' }

		write_str(mut writer, prefix)!
		write_str(mut writer, connector)!
		write_str(mut writer, child.name)!
		if child.is_dir {
			write_str(mut writer, '/\n')!
		} else {
			write_str(mut writer, '\n')!
		}

		if child.is_dir && child.children.len > 0 && (max_depth <= 0 || depth + 1 < max_depth) {
			next_prefix := if is_last { '${prefix}    ' } else { '${prefix}│   ' }
			render_tree_node(child, next_prefix, depth + 1, max_depth, mut writer)!
		}
	}
}

fn sort_tree_children(mut children []TreeNode) {
	children.sort_with_compare(fn (a &TreeNode, b &TreeNode) int {
		if a.is_dir != b.is_dir {
			return if a.is_dir { -1 } else { 1 }
		}

		return if a.name < b.name {
			-1
		} else if a.name > b.name {
			1
		} else {
			0
		}
	})
}
