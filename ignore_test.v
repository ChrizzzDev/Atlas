module main

import os

fn rules_from(content string) &IgnoreRules {
	return &IgnoreRules{
		patterns: parse_ignore_patterns(content)
	}
}

fn test_comments_blank_lines_and_crlf() {
	r := rules_from('# comment\n\n*.tmp\r\n   \n')
	assert r.patterns.len == 1
	assert r.skip_file('', 'a.tmp', '.tmp')
	assert !r.skip_file('', 'a.txt', '.txt')
}

fn test_basename_patterns_match_at_any_depth() {
	r := rules_from('*.tmp\nsecret.txt')
	assert r.skip_file('a/b', 'x.tmp', '.tmp')
	assert r.skip_file('', 'secret.txt', '.txt')
	assert r.skip_file('deep/er', 'secret.txt', '.txt')
	assert !r.skip_file('', 'public.txt', '.txt')
}

fn test_anchored_patterns() {
	r := rules_from('/docs\nsrc/generated/*.v')
	assert r.skip_dir('', 'docs')
	assert !r.skip_dir('src', 'docs')
	assert r.skip_file('src/generated', 'a.v', '.v')
	assert !r.skip_file('src', 'a.v', '.v')
	assert !r.skip_file('other/src/generated', 'a.v', '.v')
}

fn test_dir_only_patterns() {
	r := rules_from('cache/')
	assert r.skip_dir('', 'cache')
	assert r.skip_dir('a', 'cache')
	assert !r.skip_file('', 'cache', '')
}

fn test_double_star() {
	r := rules_from('**/gen\nout/**\na/**/z.txt')
	assert r.skip_dir('', 'gen')
	assert r.skip_dir('x/y', 'gen')
	assert !r.skip_dir('', 'out')
	assert r.skip_file('out', 'f.txt', '.txt')
	assert r.skip_file('out/deep', 'f.txt', '.txt')
	assert r.skip_file('a', 'z.txt', '.txt')
	assert r.skip_file('a/b/c', 'z.txt', '.txt')
	assert !r.skip_file('b', 'z.txt', '.txt')
}

fn test_negation_last_match_wins() {
	r := rules_from('*.log\n!keep.log')
	assert r.skip_file('', 'a.log', '.log')
	assert !r.skip_file('', 'keep.log', '.log')

	r2 := rules_from('!keep.log\n*.log')
	assert r2.skip_file('', 'keep.log', '.log')
}

fn test_negation_can_reinclude_builtin_defaults() {
	r := rules_from('!bin')
	assert !r.skip_dir('', 'bin')
	assert r.skip_dir('', 'node_modules')
	assert is_ignored_file('debug.log', '.log')
	r2 := rules_from('!*.log')
	assert !r2.skip_file('', 'debug.log', '.log')
}

fn test_glob_classes_and_escapes() {
	assert glob_segment('file?.txt', 'file1.txt')
	assert !glob_segment('file?.txt', 'file.txt')
	assert glob_segment('[a-c]x', 'bx')
	assert !glob_segment('[a-c]x', 'dx')
	assert glob_segment('[!a-c]x', 'dx')
	assert glob_segment('*.tar.*', 'a.tar.gz')
	assert glob_segment('a*b*c', 'aXXbYYc')
	assert !glob_segment('a*b*c', 'aXXbYY')
	assert glob_segment('\\*star', '*star')
	assert !glob_segment('\\*star', 'xstar')
	assert glob_segment('[abc', '[abc')
}

fn test_escaped_leading_hash_and_bang() {
	r := rules_from('\\#notes\n\\!wow')
	assert r.skip_file('', '#notes', '')
	assert r.skip_file('', '!wow', '')
}

fn test_default_behaviour_without_atlasignore() {
	r := &IgnoreRules{}
	assert r.skip_dir('', 'node_modules')
	assert !r.skip_dir('', 'src')
	assert r.skip_file('', '.DS_Store', '')
	assert !r.skip_file('', 'README', '')
}

fn test_scan_honours_atlasignore() {
	root := os.join_path(os.temp_dir(), 'atlas-ignore-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'src', 'generated'), os.MkdirParams{}) or { panic(err) }
	os.mkdir_all(os.join_path(root, 'docs'), os.MkdirParams{}) or { panic(err) }
	os.mkdir_all(os.join_path(root, 'bin'), os.MkdirParams{}) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	os.write_file(os.join_path(root, '.atlasignore'), 'docs/\n*.tmp\nsrc/generated/\n!bin\n') or {
		panic(err)
	}
	os.write_file(os.join_path(root, 'src', 'main.v'), 'fn main() {}\n') or { panic(err) }
	os.write_file(os.join_path(root, 'src', 'scratch.tmp'), 'x') or { panic(err) }
	os.write_file(os.join_path(root, 'src', 'generated', 'g.v'), 'x\n') or { panic(err) }
	os.write_file(os.join_path(root, 'docs', 'guide.md'), 'x\n') or { panic(err) }
	os.write_file(os.join_path(root, 'bin', 'tool.sh'), 'echo\n') or { panic(err) }

	project := scan_project(root) or { panic(err) }
	paths := project.files.map(it.path.replace('\\', '/'))
	assert 'src/main.v' in paths
	assert 'bin/tool.sh' in paths
	assert 'src/scratch.tmp' !in paths
	assert 'src/generated/g.v' !in paths
	assert 'docs/guide.md' !in paths

	summary := scan_project_summary(root, false) or { panic(err) }
	assert summary.files == project.files.len

	tree := scan_project_tree(root, 0) or { panic(err) }
	top := tree.children.map(it.name)
	assert 'docs' !in top
	assert 'bin' in top
}

fn test_nested_relative_paths() {
	root := os.join_path(os.temp_dir(), 'atlas-nested-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'a', 'b'), os.MkdirParams{}) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	os.write_file(os.join_path(root, 'a', 'b', 'x.v'), 'x\n') or { panic(err) }

	project := scan_project(root) or { panic(err) }
	assert project.files.map(it.path.replace('\\', '/')) == ['a/b/x.v']
}
