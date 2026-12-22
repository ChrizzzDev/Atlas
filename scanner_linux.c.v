module main

#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>

import os

fn C.readdir(voidptr) &C.dirent
fn C.dirfd(dirp voidptr) int
fn C.openat(dirfd int, pathname &char, flags int) int
fn C.read(fd int, buf voidptr, count uint) int
fn C.close(fd int) int

fn scan_fd_contents(fd int, mut buffer []u8) ?FileScan {
	mut total_size := i64(0)
	mut lines := 0
	mut last_byte := u8(0)

	for {
		n := C.read(fd, buffer.data, uint(buffer.len))
		if n < 0 {
			if C.errno == C.EINTR {
				continue
			}
			return none
		}
		if n == 0 {
			break
		}
		m := int(n)
		total_size += i64(m)
		chunk_lines, is_bin := count_newlines_and_check_binary(&u8(buffer.data), m)
		if is_bin {
			return FileScan{
				is_binary: true
			}
		}
		lines += chunk_lines
		last_byte = buffer[m - 1]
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

fn scan_fd_deps(fd int, rel_file string, ext string, mut buffer []u8, mut analyzer DependencyAnalyzer) bool {
	analyzer.start_file(rel_file, ext)

	for {
		n := C.read(fd, buffer.data, uint(buffer.len))
		if n < 0 {
			if C.errno == C.EINTR {
				continue
			}
			analyzer.discard_file()
			return false
		}
		if n == 0 {
			break
		}
		m := int(n)
		if C.memchr(buffer.data, 0, uint(m)) != unsafe { nil } {
			analyzer.discard_file()
			return false
		}
		analyzer.consume_chunk(buffer[..m])
	}

	analyzer.finish_file(FileInfo{})
	return true
}

fn scan_deps_dir_linux(full_path string, rel_path string, self_dir string, self_name string, rules &IgnoreRules, mut buffer []u8, mut analyzer DependencyAnalyzer, mut out DepsWorkerResult, mut subdirs []DirTask, registry &LangRegistry) {
	dir := C.opendir(&char(full_path.str))
	if isnil(dir) {
		return
	}
	defer {
		C.closedir(dir)
	}

	dfd := C.dirfd(dir)
	check_self := full_path == self_dir

	for {
		ent := C.readdir(dir)
		if isnil(ent) {
			break
		}
		unsafe {
			name_ptr := &u8(&ent.d_name[0])
			if name_ptr[0] == 0 || (name_ptr[0] == `.` && name_ptr[1] == 0)
				|| (name_ptr[0] == `.` && name_ptr[1] == `.` && name_ptr[2] == 0) {
				continue
			}
			if ent.d_type == C.DT_LNK {
				continue
			}

			name_len := C.strlen(&char(name_ptr))
			name_view := tos(name_ptr, int(name_len))

			if ent.d_type == C.DT_DIR {
				if rules.skip_dir(rel_path, name_view) {
					continue
				}
				dir_name := name_view.clone()
				child_rel := if rel_path.len == 0 {
					dir_name
				} else {
					'${rel_path}/${dir_name}'
				}
				out.directories << child_rel
				subdirs << DirTask{
					full_path: '${full_path}/${dir_name}'
					rel_path:  child_rel
				}
				continue
			}

			mut is_reg := ent.d_type == C.DT_REG
			if ent.d_type == C.DT_UNKNOWN {
				entry_full := '${full_path}/${name_view}'
				metadata := os.lstat(entry_full) or { continue }
				ft := metadata.get_filetype()
				if ft == .symbolic_link {
					continue
				}
				if ft == .directory {
					if rules.skip_dir(rel_path, name_view) {
						continue
					}
					dir_name := name_view.clone()
					child_rel := if rel_path.len == 0 {
						dir_name
					} else {
						'${rel_path}/${dir_name}'
					}
					out.directories << child_rel
					subdirs << DirTask{
						full_path: entry_full
						rel_path:  child_rel
					}
					continue
				}
				is_reg = ft == .regular
			}

			if !is_reg {
				continue
			}
			if check_self && name_view == self_name {
				continue
			}

			ext_view := ext_slice(name_view)
			if rules.skip_file(rel_path, name_view, ext_view) {
				continue
			}

			file_name := name_view.clone()
			file_rel := if rel_path.len == 0 {
				file_name
			} else {
				'${rel_path}/${file_name}'
			}

			if registry.is_ignored(ext_view) {
				out.files << FileInfo{ path: file_rel }
				continue
			}

			mut active_ext := ext_view.clone()
			if active_ext.len == 0 {
				if _ := registry.find_by_ext(ext_view) {
					active_ext = ext_view
				} else {
					out.files << FileInfo{ path: file_rel }
					continue
				}
			}

			fd := if dfd >= 0 {
				C.openat(dfd, &char(name_ptr), C.O_RDONLY | C.O_NOFOLLOW)
			} else {
				entry_full := '${full_path}/${file_name}'
				C.open(&char(entry_full.str), C.O_RDONLY | C.O_NOFOLLOW)
			}
			if fd < 0 {
				continue
			}

			ok := scan_fd_deps(fd, file_rel, active_ext, mut buffer, mut analyzer)
			C.close(fd)
			if !ok {
				continue
			}

			out.files << FileInfo{
				path:      file_rel
				extension: active_ext
			}
		}
	}
}

fn list_scan_entries_linux(path string) ![]ScanEntry {
	dir := C.opendir(&char(path.str))
	if isnil(dir) {
		return error('cannot open directory: ${path}')
	}
	defer {
		C.closedir(dir)
	}

	mut entries := []ScanEntry{cap: 16}
	for {
		ent := C.readdir(dir)
		if isnil(ent) {
			break
		}
		unsafe {
			name := &u8(&ent.d_name[0])
			if name[0] == 0 || (name[0] == `.` && name[1] == 0)
				|| (name[0] == `.` && name[1] == `.` && name[2] == 0) {
				continue
			}
			kind := if ent.d_type == C.DT_REG {
				ScanEntryKind.file
			} else if ent.d_type == C.DT_DIR {
				ScanEntryKind.directory
			} else if ent.d_type == C.DT_LNK {
				ScanEntryKind.link
			} else if ent.d_type == C.DT_UNKNOWN {
				ScanEntryKind.unknown
			} else {
				// Skip FIFOs, sockets, and block/char devices so open/read never blocks.
				continue
			}
			entries << ScanEntry{
				name: tos_clone(name)
				kind: kind
			}
		}
	}
	return entries
}

// Fast streaming summary scan of a single directory on Linux using openat(),
// avoiding full_path construction and entry string cloning for regular files.
fn scan_summary_dir_linux(full_path string, rel_path string, top_dir string, self_dir string, self_name string, rules &IgnoreRules, collect_ext bool, mut buffer []u8, mut summary ProjectSummary, mut subdirs []DirTask) {
	dir := C.opendir(&char(full_path.str))
	if isnil(dir) {
		return
	}
	defer {
		C.closedir(dir)
	}

	dfd := C.dirfd(dir)
	check_self := full_path == self_dir

	mut dir_files := 0
	mut dir_size := i64(0)
	mut dir_lines := 0

	for {
		ent := C.readdir(dir)
		if isnil(ent) {
			break
		}
		unsafe {
			name_ptr := &u8(&ent.d_name[0])
			if name_ptr[0] == 0 || (name_ptr[0] == `.` && name_ptr[1] == 0)
				|| (name_ptr[0] == `.` && name_ptr[1] == `.` && name_ptr[2] == 0) {
				continue
			}
			if ent.d_type == C.DT_LNK {
				continue
			}

			name_len := C.strlen(&char(name_ptr))
			name_view := tos(name_ptr, int(name_len))

			if ent.d_type == C.DT_DIR {
				if rules.skip_dir(rel_path, name_view) {
					continue
				}
				dir_name := name_view.clone()
				child_top := if top_dir.len == 0 { dir_name } else { top_dir }
				child_rel := if rel_path.len == 0 {
					dir_name
				} else {
					'${rel_path}/${dir_name}'
				}
				summary.directories++
				subdirs << DirTask{
					full_path: '${full_path}/${dir_name}'
					rel_path:  child_rel
					top_dir:   child_top
				}
				continue
			}

			mut is_reg := ent.d_type == C.DT_REG
			if ent.d_type == C.DT_UNKNOWN {
				entry_full := '${full_path}/${name_view}'
				metadata := os.lstat(entry_full) or { continue }
				ft := metadata.get_filetype()
				if ft == .symbolic_link {
					continue
				}
				if ft == .directory {
					if rules.skip_dir(rel_path, name_view) {
						continue
					}
					dir_name := name_view.clone()
					child_top := if top_dir.len == 0 { dir_name } else { top_dir }
					child_rel := if rel_path.len == 0 {
						dir_name
					} else {
						'${rel_path}/${dir_name}'
					}
					summary.directories++
					subdirs << DirTask{
						full_path: entry_full
						rel_path:  child_rel
						top_dir:   child_top
					}
					continue
				}
				is_reg = ft == .regular
			}

			if !is_reg {
				continue
			}
			if check_self && name_view == self_name {
				continue
			}

			ext_view := ext_slice(name_view)
			if rules.skip_file(rel_path, name_view, ext_view) {
				continue
			}

			fd := if dfd >= 0 {
				C.openat(dfd, &char(name_ptr), C.O_RDONLY | C.O_NOFOLLOW)
			} else {
				entry_full := '${full_path}/${name_view}'
				C.open(&char(entry_full.str), C.O_RDONLY | C.O_NOFOLLOW)
			}
			if fd < 0 {
				continue
			}

			scan := scan_fd_contents(fd, mut buffer) or {
				C.close(fd)
				continue
			}
			C.close(fd)
			if scan.is_binary {
				continue
			}

			dir_files++
			dir_size += scan.size
			dir_lines += scan.lines
			record_file_summary(rel_path, name_view, ext_view, scan.size, scan.lines,
				collect_ext, mut summary)
		}
	}

	flush_dir_stats(top_dir, dir_files, dir_size, dir_lines, mut summary)
}
