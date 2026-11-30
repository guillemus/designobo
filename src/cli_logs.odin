package designobo

import "app:applog"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

@(private = "file")
DEFAULT_LINES :: 40

cli_logs :: proc(raw: []string) -> int {
	args, parse_err := cli_parse(raw)
	if parse_err != "" {
		fmt.eprintln("designobo:", parse_err)
		return 1
	}

	line_count := DEFAULT_LINES
	if count_flag, has_count := args.flags["n"]; has_count {
		parsed, ok := strconv.parse_int(count_flag)
		if !ok || parsed < 1 {
			fmt.eprintln("designobo: -n takes a number of lines")
			return 1
		}
		line_count = parsed
	}

	log_path := applog.path()
	data, read_err := os.read_entire_file(log_path, context.allocator)
	if read_err != nil {
		fmt.eprintln("designobo: nothing logged yet at", log_path)
		return 0
	}

	trimmed := strings.trim_right(string(data), "\n")
	lines := strings.split_lines(trimmed)
	first := max(len(lines) - line_count, 0)
	for line in lines[first:] {
		fmt.println(line)
	}
	fmt.eprintln(log_path)
	return 0
}
