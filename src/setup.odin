package designobo

import "app:config"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

SKILL_TEMPLATE :: #load("../assets/skill/SKILL.md", string)
SKILL_OWNED :: "Installed by Designobo"
SETUP_SKILLS_DIR :: ".agents/skills"

Setup_Item :: struct {
	ok:          bool,
	detail, err: string,
}

Setup_Agent :: struct {
	id, name, skills, probe: string,
}

@(rodata)
SETUP_AGENTS := [?]Setup_Agent {
	{"claude-code", "Claude Code", ".claude/skills", ".claude"},
	{"windsurf", "Windsurf", ".codeium/windsurf/skills", ".codeium/windsurf"},
	{"antigravity", "Antigravity", ".gemini/config/skills", ".gemini/antigravity"},
	{"amp", "Amp", ".config/agents/skills", ".config/amp"},
	{"goose", "Goose", ".config/goose/skills", ".config/goose"},
	{"kiro", "Kiro", ".kiro/skills", ".kiro"},
}

Setup_Agent_State :: struct {
	found, linked: bool,
	err:           string,
}

Setup_Report :: struct {
	link, skill: Setup_Item,
	agents:      [len(SETUP_AGENTS)]Setup_Agent_State,
	on_path:     bool,
	path_file:   string,
	path_line:   string,
	ran:         bool,
}

Setup_Paths :: struct {
	home, bin_dir, link:   string,
	skill_dir, skill_file: string,
}

setup_paths :: proc() -> Setup_Paths {
	paths: Setup_Paths
	paths.home = config.env.home
	paths.bin_dir = fmt.aprintf("%s/.local/bin", paths.home)
	paths.link = fmt.aprintf("%s/designobo", paths.bin_dir)
	paths.skill_dir = fmt.aprintf("%s/%s/designobo", paths.home, SETUP_SKILLS_DIR)
	paths.skill_file = fmt.aprintf("%s/SKILL.md", paths.skill_dir)
	return paths
}

@(private = "file")
SETUP_PATH_MAX :: 4096

setup_real :: proc(path: string) -> string {
	resolved_buf: [SETUP_PATH_MAX]u8
	path_cstring := strings.clone_to_cstring(path, context.temp_allocator)
	resolved := posix.realpath(path_cstring, raw_data(resolved_buf[:]))
	if resolved == nil do return ""

	return strings.clone_from_cstring(resolved)
}

setup_exe :: proc() -> string {
	@(static) cached: string
	if cached == "" {
		context.allocator = os.heap_allocator()
		path, _ := os.get_executable_path(context.allocator)
		if image := config.env.appimage; image != "" {
			path = image
		}

		cached = setup_real(path)
		if cached == "" do cached = path
	}

	return cached
}

cached_setup_command: string

setup_command :: proc() -> string {
	if cached_setup_command == "" {
		context.allocator = context.temp_allocator
		paths := setup_paths()
		exe := setup_exe()

		cached_setup_command = exe
		if setup_real(paths.link) == exe && setup_on_path(paths) {
			cached_setup_command = "designobo"
		}
	}

	return cached_setup_command
}

setup_bundled :: proc(exe: string) -> bool {
	return strings.contains(exe, ".app/Contents/MacOS/")
}

setup_temporary :: proc(exe: string) -> bool {
	return strings.contains(exe, "/AppTranslocation/") || strings.has_prefix(exe, "/Volumes/")
}

setup_tilde :: proc(paths: Setup_Paths, path: string) -> string {
	if strings.has_prefix(path, paths.home) {
		return fmt.aprintf("~%s", path[len(paths.home):])
	}

	return path
}

setup_skill_text :: proc(paths: Setup_Paths, exe: string) -> string {
	command := exe
	if setup_real(paths.link) == exe && setup_on_path(paths) do command = "designobo"
	text, _ := strings.replace_all(SKILL_TEMPLATE, "{{designobo}}", command)
	return text
}

setup_write :: proc(path, text: string) -> bool {
	new_path := fmt.aprintf("%s.new", path)
	if os.write_entire_file(new_path, text) != nil {
		return false
	}

	if os.rename(new_path, path) != nil {
		_ = os.remove(new_path)
		return false
	}

	return true
}

setup_symlink :: proc(target, path: string) -> bool {
	new_path := fmt.aprintf("%s.new", path)
	_ = os.remove(new_path)
	if os.symlink(target, new_path) != nil {
		return false
	}

	if os.rename(new_path, path) != nil {
		_ = os.remove(new_path)
		return false
	}

	return true
}

setup_dir :: proc(path: string) -> bool {
	err := os.make_directory_all(path)
	return err == nil || os.is_dir(path)
}

setup_is_link :: proc(path: string) -> bool {
	_, err := os.read_link(path, context.allocator)
	return err == nil
}

setup_link :: proc(paths: Setup_Paths, exe: string) -> Setup_Item {
	item: Setup_Item
	shown := setup_tilde(paths, paths.link)
	if setup_temporary(exe) {
		item.err = "Move Designobo to Applications, then open it again"
		return item
	}

	if setup_is_link(paths.link) {
		if setup_real(paths.link) == exe {
			item.ok = true
			item.detail = shown
			return item
		}

		if !setup_bundled(exe) && os.exists(paths.link) {
			item.ok = true
			item.detail = fmt.aprintf("Kept %s", shown)
			return item
		}
	} else if os.exists(paths.link) {
		item.err = fmt.aprintf("%s already exists", shown)
		return item
	}

	if !setup_dir(paths.bin_dir) || !setup_symlink(exe, paths.link) {
		item.err = fmt.aprintf("Can't write %s", shown)
		return item
	}

	item.ok = true
	item.detail = shown
	return item
}

setup_write_skill :: proc(paths: Setup_Paths, exe: string) -> Setup_Item {
	item: Setup_Item
	shown := setup_tilde(paths, paths.skill_dir)
	text := setup_skill_text(paths, exe)
	current, read_err := os.read_entire_file(paths.skill_file, context.allocator)

	if read_err == nil {
		current_text := string(current)
		if !strings.contains(current_text, SKILL_OWNED) {
			item.err = fmt.aprintf("%s already exists", shown)
			return item
		}

		if current_text == text || !setup_bundled(exe) {
			item.ok = true
			item.detail = shown
			return item
		}
	}

	if !setup_dir(paths.skill_dir) || !setup_write(paths.skill_file, text) {
		item.err = fmt.aprintf("Can't write %s", shown)
		return item
	}

	item.ok = true
	item.detail = shown
	return item
}

setup_agent_path :: proc(paths: Setup_Paths, agent: Setup_Agent) -> string {
	return fmt.aprintf("%s/%s/designobo", paths.home, agent.skills)
}

setup_agent_linked :: proc(paths: Setup_Paths, agent: Setup_Agent) -> bool {
	path := setup_agent_path(paths, agent)
	if !setup_is_link(path) do return false

	target := setup_real(path)
	return target != "" && target == setup_real(paths.skill_dir)
}

setup_agent_state :: proc(paths: Setup_Paths, agent: Setup_Agent) -> Setup_Agent_State {
	probe_path := fmt.aprintf("%s/%s", paths.home, agent.probe)
	state := Setup_Agent_State {
		found  = os.exists(probe_path),
		linked = setup_agent_linked(paths, agent),
	}
	return state
}

setup_link_agent :: proc(paths: Setup_Paths, agent: Setup_Agent) -> string {
	if setup_agent_linked(paths, agent) do return ""

	path := setup_agent_path(paths, agent)
	shown := setup_tilde(paths, path)
	if os.exists(path) do return fmt.aprintf("%s already exists", shown)

	dir, _ := os.split_path(path)
	if !setup_dir(dir) || !setup_symlink(paths.skill_dir, path) {
		return fmt.aprintf("Can't write %s", shown)
	}

	return ""
}

setup_unlink_agent :: proc(paths: Setup_Paths, agent: Setup_Agent) -> string {
	if !setup_agent_linked(paths, agent) do return ""

	path := setup_agent_path(paths, agent)
	path_cstring := strings.clone_to_cstring(path, context.temp_allocator)
	if posix.unlink(path_cstring) != .OK {
		return fmt.aprintf("Can't remove %s", setup_tilde(paths, path))
	}

	return ""
}

setup_login_shell :: proc() -> string {
	if config.env.shell != "" do return config.env.shell

	if entry := posix.getpwuid(posix.getuid()); entry != nil && entry.pw_shell != nil {
		return strings.clone_from_cstring(entry.pw_shell, context.temp_allocator)
	}

	return "/bin/zsh"
}

@(private = "file")
login_path_known: bool
@(private = "file")
login_path_value: string

// setup_login_path is the PATH the login shell gives a terminal. A GUI app's PATH doesn't have what
// the shell profile adds, so the shell is asked once.
setup_login_path :: proc() -> string {
	if login_path_known do return login_path_value
	login_path_known = true

	heap := os.heap_allocator()
	shell := setup_login_shell()
	script := `printf 'designobo-path:%s\n' "$PATH"`
	if strings.has_suffix(shell, "fish") {
		script = `printf 'designobo-path:%s\n' (string join : $PATH)`
	}
	state, stdout, _, err := os.process_exec({command = {shell, "-l", "-c", script}}, heap)
	defer delete(stdout, heap)
	if err != nil || !state.success do return ""

	mark := "designobo-path:"
	text := string(stdout)
	at := strings.index(text, mark)
	if at < 0 do return ""

	line := text[at + len(mark):]
	if end := strings.index_byte(line, '\n'); end >= 0 do line = line[:end]
	login_path_value = strings.clone(strings.trim_space(line), heap)
	return login_path_value
}

setup_path_has :: proc(path_variable, dir: string) -> bool {
	for part in strings.split(path_variable, ":", context.temp_allocator) {
		if part == dir do return true
	}

	return false
}

setup_on_path :: proc(paths: Setup_Paths) -> bool {
	if setup_path_has(config.env.path, paths.bin_dir) do return true

	configs := [?]string {
		".zshrc",
		".zprofile",
		".zshenv",
		".bash_profile",
		".bashrc",
		".profile",
		".config/fish/config.fish",
		".config/fish/fish_variables",
	}
	for name in configs {
		config_path := fmt.aprintf("%s/%s", paths.home, name)
		text, err := os.read_entire_file(config_path, context.allocator)
		if err == nil && strings.contains(string(text), ".local/bin") {
			return true
		}
	}

	return setup_path_has(setup_login_path(), paths.bin_dir)
}

// setup_path_fix names the profile that puts ~/.local/bin on the PATH, and the line to add to it.
setup_path_fix :: proc() -> (file, line: string) {
	shell := setup_login_shell()
	switch {
	case strings.has_suffix(shell, "fish"):
		return "~/.config/fish/config.fish", "fish_add_path ~/.local/bin"
	case strings.has_suffix(shell, "bash"):
		return "~/.bash_profile", `export PATH="$HOME/.local/bin:$PATH"`
	case strings.has_suffix(shell, "zsh"):
		return "~/.zshrc", `export PATH="$HOME/.local/bin:$PATH"`
	}

	return "~/.profile", `export PATH="$HOME/.local/bin:$PATH"`
}

setup_path_report :: proc(report: ^Setup_Report, paths: Setup_Paths) {
	report.on_path = setup_on_path(paths)
	if !report.on_path {
		report.path_file, report.path_line = setup_path_fix()
	}
}

setup_check :: proc() -> Setup_Report {
	report: Setup_Report
	paths := setup_paths()
	exe := setup_exe()

	linked := setup_is_link(paths.link) && os.exists(paths.link)
	if linked && setup_bundled(exe) {
		linked = setup_real(paths.link) == exe
	}

	if linked {
		report.link = {
			ok     = true,
			detail = setup_tilde(paths, paths.link),
		}
	}

	if os.exists(paths.skill_file) {
		report.skill = {
			ok     = true,
			detail = setup_tilde(paths, paths.skill_dir),
		}
	}

	for agent, i in SETUP_AGENTS {
		report.agents[i] = setup_agent_state(paths, agent)
	}

	if linked do setup_path_report(&report, paths)
	return report
}

setup_run :: proc(picked: []bool, remove_others: bool) -> Setup_Report {
	report: Setup_Report
	paths := setup_paths()
	exe := setup_exe()

	report.ran = true
	report.link = setup_link(paths, exe)
	report.skill = setup_write_skill(paths, exe)

	for agent, i in SETUP_AGENTS {
		err: string
		if report.skill.ok && picked[i] {
			err = setup_link_agent(paths, agent)
		} else if report.skill.ok && remove_others {
			err = setup_unlink_agent(paths, agent)
		}

		report.agents[i] = setup_agent_state(paths, agent)
		report.agents[i].err = err
	}

	setup_path_report(&report, paths)
	cached_setup_command = ""
	return report
}

setup_skill_installed :: proc() -> bool {
	return os.exists(setup_paths().skill_file)
}

setup_refresh :: proc() {
	context.allocator = context.temp_allocator
	exe := setup_exe()
	paths := setup_paths()
	if setup_bundled(exe) && os.exists(paths.skill_file) {
		_ = setup_write_skill(paths, exe)
	}
}

cli_setup :: proc(raw: []string) -> int {
	args, parse_err := cli_parse(raw)
	if parse_err != "" {
		fmt.eprintln("designobo:", parse_err)
		return 1
	}

	picked: [len(SETUP_AGENTS)]bool
	if agent_list := args.flags["agents"]; agent_list != "" {
		for asked_id in strings.split(agent_list, ",") {
			known := false
			for agent, i in SETUP_AGENTS {
				if agent.id != strings.trim_space(asked_id) {
					continue
				}

				picked[i] = true
				known = true
			}

			if !known {
				fmt.eprintf("designobo: unknown agent %q\n", asked_id)
				return 1
			}
		}
	}

	report := setup_run(picked[:], false)
	exit_code := 0
	if report.link.ok {
		fmt.println("command:", report.link.detail)
	} else {
		fmt.eprintln("designobo:", report.link.err)
		exit_code = 1
	}

	if report.skill.ok {
		fmt.println("skill:", report.skill.detail)
	} else {
		fmt.eprintln("designobo:", report.skill.err)
		exit_code = 1
	}

	for agent, i in SETUP_AGENTS {
		state := report.agents[i]
		if state.err != "" {
			fmt.eprintln("designobo:", state.err)
			exit_code = 1
		} else if state.linked {
			fmt.printf("%s: linked\n", agent.id)
		}
	}

	if report.link.ok && !report.on_path {
		fmt.printfln(
			"to run designobo in a terminal, add this to %s: %s",
			report.path_file,
			report.path_line,
		)
	}

	return exit_code
}
