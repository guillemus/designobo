package designobo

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
	ran:         bool,
}

Setup_Paths :: struct {
	home, bin_dir, link:   string,
	skill_dir, skill_file: string,
}

setup_paths :: proc() -> (p: Setup_Paths) {
	p.home = os.get_env("HOME", context.allocator)
	p.bin_dir = fmt.aprintf("%s/.local/bin", p.home)
	p.link = fmt.aprintf("%s/designobo", p.bin_dir)
	p.skill_dir = fmt.aprintf("%s/%s/designobo", p.home, SETUP_SKILLS_DIR)
	p.skill_file = fmt.aprintf("%s/SKILL.md", p.skill_dir)
	return
}

setup_real :: proc(path: string) -> string {
	buf: [4096]u8
	got := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator), raw_data(buf[:]))
	if got == nil do return ""
	return strings.clone_from_cstring(got)
}

setup_exe :: proc() -> string {
	@(static) cached: string
	if cached == "" {
		context.allocator = os.heap_allocator()
		path, _ := os.get_executable_path(context.allocator)
		if image := os.get_env("APPIMAGE", context.allocator); image != "" do path = image
		cached = setup_real(path)
		if cached == "" do cached = path
	}
	return cached
}

setup_cmd: string

setup_command :: proc() -> string {
	if setup_cmd == "" {
		context.allocator = context.temp_allocator
		p := setup_paths()
		exe := setup_exe()
		setup_cmd = setup_real(p.link) == exe && setup_on_path(p) ? "designobo" : exe
	}
	return setup_cmd
}

setup_bundled :: proc(exe: string) -> bool {
	return strings.contains(exe, ".app/Contents/MacOS/")
}

setup_temporary :: proc(exe: string) -> bool {
	return strings.contains(exe, "/AppTranslocation/") || strings.has_prefix(exe, "/Volumes/")
}

setup_tilde :: proc(p: Setup_Paths, path: string) -> string {
	if strings.has_prefix(path, p.home) do return fmt.aprintf("~%s", path[len(p.home):])
	return path
}

setup_skill_text :: proc(exe: string) -> string {
	text, _ := strings.replace_all(SKILL_TEMPLATE, "{{designobo}}", exe)
	return text
}

setup_write :: proc(path, text: string) -> bool {
	tmp := fmt.aprintf("%s.new", path)
	if os.write_entire_file(tmp, text) != nil do return false
	if os.rename(tmp, path) != nil {
		_ = os.remove(tmp)
		return false
	}
	return true
}

setup_symlink :: proc(target, path: string) -> bool {
	tmp := fmt.aprintf("%s.new", path)
	_ = os.remove(tmp)
	if os.symlink(target, tmp) != nil do return false
	if os.rename(tmp, path) != nil {
		_ = os.remove(tmp)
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

setup_link :: proc(p: Setup_Paths, exe: string) -> (item: Setup_Item) {
	shown := setup_tilde(p, p.link)
	if setup_temporary(exe) {
		item.err = "Move Designobo to Applications, then open it again"
		return
	}

	if setup_is_link(p.link) {
		if setup_real(p.link) == exe {
			item.ok, item.detail = true, shown
			return
		}
		if !setup_bundled(exe) && os.exists(p.link) {
			item.ok, item.detail = true, fmt.aprintf("Kept %s", shown)
			return
		}
	} else if os.exists(p.link) {
		item.err = fmt.aprintf("%s already exists", shown)
		return
	}

	if !setup_dir(p.bin_dir) || !setup_symlink(exe, p.link) {
		item.err = fmt.aprintf("Can't write %s", shown)
		return
	}
	item.ok, item.detail = true, shown
	return
}

setup_write_skill :: proc(p: Setup_Paths, exe: string) -> (item: Setup_Item) {
	shown := setup_tilde(p, p.skill_dir)
	text := setup_skill_text(exe)
	current, read_err := os.read_entire_file(p.skill_file, context.allocator)

	if read_err == nil {
		if !strings.contains(string(current), SKILL_OWNED) {
			item.err = fmt.aprintf("%s already exists", shown)
			return
		}
		if string(current) == text || !setup_bundled(exe) {
			item.ok, item.detail = true, shown
			return
		}
	}

	if !setup_dir(p.skill_dir) || !setup_write(p.skill_file, text) {
		item.err = fmt.aprintf("Can't write %s", shown)
		return
	}
	item.ok, item.detail = true, shown
	return
}

setup_agent_path :: proc(p: Setup_Paths, agent: Setup_Agent) -> string {
	return fmt.aprintf("%s/%s/designobo", p.home, agent.skills)
}

setup_agent_linked :: proc(p: Setup_Paths, agent: Setup_Agent) -> bool {
	path := setup_agent_path(p, agent)
	if !setup_is_link(path) do return false
	target := setup_real(path)
	return target != "" && target == setup_real(p.skill_dir)
}

setup_agent_state :: proc(p: Setup_Paths, agent: Setup_Agent) -> Setup_Agent_State {
	return {found = os.exists(fmt.aprintf("%s/%s", p.home, agent.probe)), linked = setup_agent_linked(p, agent)}
}

setup_link_agent :: proc(p: Setup_Paths, agent: Setup_Agent) -> string {
	if setup_agent_linked(p, agent) do return ""
	path := setup_agent_path(p, agent)
	shown := setup_tilde(p, path)
	if os.exists(path) do return fmt.aprintf("%s already exists", shown)
	dir, _ := os.split_path(path)
	if !setup_dir(dir) || !setup_symlink(p.skill_dir, path) do return fmt.aprintf("Can't write %s", shown)
	return ""
}

setup_unlink_agent :: proc(p: Setup_Paths, agent: Setup_Agent) -> string {
	if !setup_agent_linked(p, agent) do return ""
	path := setup_agent_path(p, agent)
	if posix.unlink(strings.clone_to_cstring(path, context.temp_allocator)) != .OK {
		return fmt.aprintf("Can't remove %s", setup_tilde(p, path))
	}
	return ""
}

setup_on_path :: proc(p: Setup_Paths) -> bool {
	for part in strings.split(os.get_env("PATH", context.allocator), ":") {
		if part == p.bin_dir do return true
	}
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
		text, err := os.read_entire_file(fmt.aprintf("%s/%s", p.home, name), context.allocator)
		if err == nil && strings.contains(string(text), ".local/bin") do return true
	}
	return false
}

setup_check :: proc() -> (report: Setup_Report) {
	p := setup_paths()
	exe := setup_exe()
	linked := setup_is_link(p.link) && os.exists(p.link)
	if linked && setup_bundled(exe) do linked = setup_real(p.link) == exe
	if linked do report.link = {
		ok     = true,
		detail = setup_tilde(p, p.link),
	}
	if os.exists(p.skill_file) do report.skill = {
		ok     = true,
		detail = setup_tilde(p, p.skill_dir),
	}
	for agent, i in SETUP_AGENTS do report.agents[i] = setup_agent_state(p, agent)
	report.on_path = true
	return
}

setup_run :: proc(picked: []bool, remove_others: bool) -> (report: Setup_Report) {
	p := setup_paths()
	exe := setup_exe()
	report.ran = true
	report.link = setup_link(p, exe)
	report.skill = setup_write_skill(p, exe)
	for agent, i in SETUP_AGENTS {
		err: string
		if report.skill.ok && picked[i] {
			err = setup_link_agent(p, agent)
		} else if report.skill.ok && remove_others {
			err = setup_unlink_agent(p, agent)
		}
		report.agents[i] = setup_agent_state(p, agent)
		report.agents[i].err = err
	}
	report.on_path = setup_on_path(p)
	setup_cmd = ""
	return
}

setup_skill_installed :: proc() -> bool {
	return os.exists(setup_paths().skill_file)
}

setup_refresh :: proc() {
	context.allocator = context.temp_allocator
	exe := setup_exe()
	p := setup_paths()
	if setup_bundled(exe) && os.exists(p.skill_file) do _ = setup_write_skill(p, exe)
}

cli_setup :: proc(raw: []string) -> int {
	args, parse_err := cli_parse(raw)
	if parse_err != "" {
		fmt.eprintln("designobo:", parse_err)
		return 1
	}
	picked: [len(SETUP_AGENTS)]bool
	if list := args.flags["agents"]; list != "" {
		for id in strings.split(list, ",") {
			known := false
			for agent, i in SETUP_AGENTS {
				if agent.id != strings.trim_space(id) do continue
				picked[i] = true
				known = true
			}
			if !known {
				fmt.eprintf("designobo: unknown agent %q\n", id)
				return 1
			}
		}
	}

	report := setup_run(picked[:], false)
	code := 0
	if report.link.ok {
		fmt.println("command:", report.link.detail)
	} else {
		fmt.eprintln("designobo:", report.link.err)
		code = 1
	}
	if report.skill.ok {
		fmt.println("skill:", report.skill.detail)
	} else {
		fmt.eprintln("designobo:", report.skill.err)
		code = 1
	}
	for agent, i in SETUP_AGENTS {
		state := report.agents[i]
		if state.err != "" {
			fmt.eprintln("designobo:", state.err)
			code = 1
		} else if state.linked {
			fmt.printf("%s: linked\n", agent.id)
		}
	}
	if report.link.ok && !report.on_path do fmt.println("add ~/.local/bin to your PATH to run designobo in a terminal")
	return code
}
