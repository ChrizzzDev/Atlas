module main

import os
import cli
import term

fn main() {
	mut app := cli.Command{
		name:        'atlas'
		usage:       '[path]'
		description: 'A lightweight CLI tool for exploring software projects.'
		execute:     execute_stats
		posix_mode:  true
		flags:       [
			cli.Flag{
				flag:        .bool
				name:        'version'
				abbrev:      'v'
				description: 'Show version information.'
			}
			cli.Flag{
				name:          'extensions'
				abbrev:        'xs'
				description:   'Show extensions statistics.'
				flag:          .bool
				default_value: ['false']
			}
			cli.Flag{
				name:          'format'
				abbrev:        'f'
				description:   'Output format.'
				flag:          .string
				default_value: ['human']
			}
		]
		commands:    [
			cli.Command{
				name:        'tree'
				description: 'Display the project structure.'
				usage:       '[path]'
				execute:     execute_tree
				flags:       [
					cli.Flag{
						name:          'depth'
						abbrev:        'd'
						description:   'Maximum tree depth.'
						flag:          .int
						default_value: ['0']
					},
				]
			},
			cli.Command{
				name:        'deps'
				description: 'Analyze imports, exports, and internal/external dependencies.'
				usage:       '[path]'
				execute:     execute_deps
				flags:       [
					cli.Flag{
						name:          'format'
						abbrev:        'f'
						description:   'Output format.'
						flag:          .string
						default_value: ['human']
					},
					cli.Flag{
						name:          'internal'
						abbrev:        'i'
						description:   'Show only internal dependencies.'
						flag:          .bool
						default_value: ['false']
					},
					cli.Flag{
						name:          'external'
						abbrev:        'e'
						description:   'Show only external dependencies.'
						flag:          .bool
						default_value: ['false']
					},
					cli.Flag{
						name:          'files'
						description:   'Show per-file dependency details.'
						flag:          .bool
						default_value: ['false']
					},
					cli.Flag{
						name:          'exports'
						description:   'Include detected exports.'
						flag:          .bool
						default_value: ['false']
					},
				]
			},
		]
	}

	app.setup()
	app.parse(os.args)
}

fn execute_stats(cmd cli.Command) ! {
	root := if cmd.args.len > 0 {
		cmd.args[0]
	} else {
		'.'
	}

	format := cmd.flags.get_string('format') or { 'human' }
	if format !in output_formats {
		println(term.fail_message('! Unknown flag value: ${format}'))
		return
	}

	show_extensions := cmd.flags.get_bool('extensions')! && format != 'json'
	summary := scan_project_summary(root, show_extensions)!
	output_summary(summary, format, show_extensions)
}

fn execute_tree(cmd cli.Command) ! {
	root := if cmd.args.len > 0 {
		cmd.args[0]
	} else {
		'.'
	}

	depth := cmd.flags.get_int('depth') or { 0 }
	tree := scan_project_tree(root, depth)!
	render_tree(tree, depth)!
}

fn execute_deps(cmd cli.Command) ! {
	root := if cmd.args.len > 0 {
		cmd.args[0]
	} else {
		'.'
	}

	format := cmd.flags.get_string('format') or { 'human' }
	if format !in output_formats {
		println(term.fail_message('! Unknown flag value: ${format}'))
		return
	}

	show_files := cmd.flags.get_bool('files')!
	show_exports := cmd.flags.get_bool('exports')!

	report := analyze_dependencies_with_options(root, DepsAnalyzeOptions{
		collect_exports: show_exports
		keep_files:      show_files
	})!

	output_deps(report, DepsOutputOptions{
		format:        format
		only_internal: cmd.flags.get_bool('internal')!
		only_external: cmd.flags.get_bool('external')!
		show_files:    show_files
		show_exports:  show_exports
	})
}
