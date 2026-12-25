package designobo

import "app:applog"
import "app:config"
import "core:c"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:thread"
import "core:time"

// Puts ~/.local/bin on the PATH a terminal gets, off the main thread. Agents don't need it, as the
// skill runs the app by its full path, so a failure isn't worth a warning in the app.

@(private = "file")
SHELL_TIMEOUT :: 5 * time.Second

@(private = "file")
SHELL_POLL :: 10 * time.Millisecond

@(private = "file")
PATH_MARK :: "designobo-path:"

@(private = "file")
ADDED_MARK :: "designobo-added"

// Appends once, on a line of its own even if the file doesn't end with one.
@(private = "file")
PROFILE_APPEND :: `{ grep -qs '# Added by Designobo' "$f" || printf '\n# Added by Designobo\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$f"; } && echo designobo-added`

Setup_Path_Result :: enum u8 {
	Present,
	Added,
	Failed,
}

@(private = "file")
path_worker: ^thread.Thread

@(private = "file")
path_result: Setup_Path_Result

setup_path_start :: proc() {
	if path_worker != nil {
		if !thread.is_done(path_worker) do return

		thread.destroy(path_worker)
	}

	path_worker = thread.create_and_start(setup_path_run, applog.thread_context())
}

setup_path_running :: proc() -> bool {
	return path_worker != nil && !thread.is_done(path_worker)
}

setup_path_wait :: proc() -> Setup_Path_Result {
	thread.join(path_worker)
	return path_result
}

@(private = "file")
setup_path_run :: proc() {
	context.allocator = context.temp_allocator
	shell := setup_login_shell()
	if setup_path_has(setup_shell_path(shell), setup_paths().bin_dir) {
		path_result = .Present
		return
	}

	path_result = .Failed
	if setup_path_add(shell) do path_result = .Added
}

setup_login_shell :: proc() -> string {
	if config.env.shell != "" do return config.env.shell

	if entry := posix.getpwuid(posix.getuid()); entry != nil && entry.pw_shell != nil {
		return strings.clone_from_cstring(entry.pw_shell, context.temp_allocator)
	}

	return "/bin/zsh"
}

// The PATH a terminal gets, or "" if the shell doesn't say. It's started the way a terminal starts
// it, so it reads the same files.
@(private = "file")
setup_shell_path :: proc(shell: string) -> string {
	flags := "-lc"
	script := `printf 'designobo-path:%s\n' "$PATH"`
	switch {
	case strings.has_suffix(shell, "fish"):
		flags = "-ilc"
		script = `printf 'designobo-path:%s\n' (string join : $PATH)`
	case strings.has_suffix(shell, "zsh"):
		flags = "-ilc"
	case strings.has_suffix(shell, "bash"):
		flags = "-ilc"
		// Linux terminals start bash without -l, so it reads .bashrc and not the login files.
		when ODIN_OS == .Linux do flags = "-ic"
	}

	output := setup_shell_output(shell, flags, script)
	mark_at := strings.last_index(output, PATH_MARK)
	if mark_at < 0 do return ""

	line := output[mark_at + len(PATH_MARK):]
	if end := strings.index_byte(line, '\n'); end >= 0 do line = line[:end]
	return strings.trim_space(line)
}

// Not interactive, so a profile that hangs can't stop it. zsh still says where ZDOTDIR is, and
// shells other than these three get the POSIX line in ~/.profile.
@(private = "file")
setup_path_add :: proc(shell: string) -> bool {
	runner := "/bin/sh"
	script := `f="$HOME/.profile"; ` + PROFILE_APPEND
	switch {
	case strings.has_suffix(shell, "fish"):
		runner = shell
		script = `fish_add_path ~/.local/bin; contains -- $HOME/.local/bin $fish_user_paths; and echo designobo-added`
	case strings.has_suffix(shell, "zsh"):
		runner = shell
		script = `f="${ZDOTDIR:-$HOME}/.zshrc"; ` + PROFILE_APPEND
	case strings.has_suffix(shell, "bash"):
		when ODIN_OS == .Linux {
			script = `f="$HOME/.bashrc"; ` + PROFILE_APPEND
		} else {
			// bash reads only the first of these, so a new .bash_profile would hide a .profile.
			script =
				`f="$HOME/.bash_profile"; [ ! -e "$f" ] && [ -e "$HOME/.profile" ] && f="$HOME/.profile"; ` +
				PROFILE_APPEND
		}
	}

	return strings.contains(setup_shell_output(runner, "-c", script), ADDED_MARK)
}

// What the shell prints before the timeout. It runs in its own session, so an interactive one can't
// take over the terminal designobo runs in, and writes to a file, so nothing it leaves running
// holds the read open.
@(private = "file")
setup_shell_output :: proc(shell, flags, script: string) -> string {
	out_file, create_err := os.create_temp_file("", "designobo-shell-*")
	if create_err != nil do return ""

	defer os.close(out_file)
	defer os.remove(os.name(out_file))

	null_fd := posix.open("/dev/null", {.RDWR})
	if null_fd < 0 do return ""

	defer posix.close(null_fd)

	argv := [?]cstring {
		strings.clone_to_cstring(shell, context.temp_allocator),
		strings.clone_to_cstring(flags, context.temp_allocator),
		strings.clone_to_cstring(script, context.temp_allocator),
		nil,
	}
	out_fd := posix.FD(os.fd(out_file))

	pid := posix.fork()
	if pid < 0 do return ""

	if pid == 0 {
		// Only async-signal-safe calls until the exec: the app has other threads.
		posix.setsid()
		posix.dup2(null_fd, posix.STDIN_FILENO)
		posix.dup2(out_fd, posix.STDOUT_FILENO)
		posix.dup2(null_fd, posix.STDERR_FILENO)
		posix.execv(argv[0], raw_data(argv[:]))
		posix._exit(127)
	}

	started := time.tick_now()
	status: c.int
	for posix.waitpid(pid, &status, {.NOHANG}) == 0 {
		if time.tick_since(started) > SHELL_TIMEOUT {
			posix.kill(-pid, .SIGKILL)
			posix.waitpid(pid, &status, {})
			break
		}

		time.sleep(SHELL_POLL)
	}

	output, read_err := os.read_entire_file(os.name(out_file), context.allocator)
	if read_err != nil do return ""

	return string(output)
}

setup_path_has :: proc(path_variable, dir: string) -> bool {
	for part in strings.split(path_variable, ":", context.temp_allocator) {
		if strings.trim_right(part, "/") == dir do return true
	}

	return false
}
