package designobo

import "app:db"
import "app:design"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

Preset :: struct {
	name, css: string,
}

PRESETS := [?]Preset {
	{"Neutral", #load("../assets/themes/neutral.css", string)},
	{"Sorbet", #load("../assets/themes/sorbet.css", string)},
	{"Terminal", #load("../assets/themes/terminal.css", string)},
	{"Editorial", #load("../assets/themes/editorial.css", string)},
}

THEME_COMMANDS :: []string {
	"list",
	"show",
	"new",
	"duplicate",
	"import",
	"set",
	"remove",
	"rename",
	"guidelines",
	"delete",
	"use",
}

PRESET_GUIDELINES :: "One primary button per screen. Everything else is secondary or ghost.\nCards sit on background with a border and the small shadow.\nAmounts and ids use the numbers font."

cli_theme :: proc(command: string, args: Cli_Args) -> string {
	switch command {
	case "theme list":
		for theme in db.theme_list() or_else nil {
			fmt.printfln("theme %d %q", theme.id, theme.name)
		}
		for preset in PRESETS {
			fmt.printfln("preset %q", preset.name)
		}
		return ""

	case "theme show":
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		vars, err := cli_theme_vars(args.positional[0])
		if err != "" do return err

		theme := design.Theme {
			vars = vars,
		}
		fmt.print(design.theme_css(&theme))

		guidelines := cli_theme_guidelines(args.positional[0])
		if guidelines != "" {
			fmt.println("\n/* Guidelines")
			for line in strings.split_lines(guidelines, context.temp_allocator) {
				if strings.trim_space(line) != "" {
					fmt.printfln("   - %s", strings.trim_space(line))
				}
			}
			fmt.println("*/")
		}
		return ""

	case "theme new":
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		vars, _ := design.theme_from_css(PRESETS[0].css)
		return cli_theme_create(cli_join(args.positional[:]), vars, PRESET_GUIDELINES)

	case "theme duplicate":
		if err := cli_need(args, 2, command); err != "" {
			return err
		}

		vars, err := cli_theme_vars(args.positional[0])
		if err != "" do return err

		return cli_theme_create(
			cli_join(args.positional[1:]),
			vars,
			cli_theme_guidelines(args.positional[0]),
		)

	case "theme import":
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		css, read_err := read_stdin()
		if read_err != nil do return fmt.aprintf("reading stdin: %v", read_err)

		vars, err := design.theme_from_css(css)
		if err != "" do return err

		return cli_theme_create(cli_join(args.positional[:]), vars)

	case "theme set":
		if err := cli_need(args, 3, command); err != "" {
			return err
		}

		theme, err := cli_theme_of(args.positional[0])
		if err != "" do return err

		value := db.Theme_Var {
			name  = strings.trim_prefix(args.positional[1], "--"),
			light = strings.trim_space(cli_join(args.positional[2:])),
		}
		if dark, has_dark := args.flags["dark"]; has_dark {
			value.dark = strings.trim_space(dark)
		} else {
			vars, read_err := db.theme_vars(theme.id)
			if read_err != nil do return cli_db_error(read_err)
			for old in vars {
				if old.name == value.name {
					value.dark = old.dark
				}
			}
		}
		if err = cli_theme_value(value); err != "" {
			return err
		}

		if db_err := db.theme_set_var(theme.id, value); db_err != nil do return cli_db_error(db_err)
		return ""

	case "theme remove":
		if err := cli_need(args, 2, command); err != "" {
			return err
		}

		theme, err := cli_theme_of(args.positional[0])
		if err != "" do return err

		if db_err := db.theme_delete_var(theme.id, strings.trim_prefix(args.positional[1], "--"));
		   db_err != nil {
			return cli_db_error(db_err)
		}
		return ""

	case "theme rename":
		if err := cli_need(args, 2, command); err != "" {
			return err
		}

		theme, err := cli_theme_of(args.positional[0])
		if err != "" do return err

		name := strings.trim_space(cli_join(args.positional[1:]))
		if err = cli_theme_name_free(name, theme.id); err != "" {
			return err
		}

		if db_err := db.theme_rename(theme.id, name); db_err != nil do return cli_db_error(db_err)
		return ""

	case "theme guidelines":
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		theme, err := cli_theme_of(args.positional[0])
		if err != "" do return err

		text := cli_join(args.positional[1:])
		if text == "" || text == "-" {
			stdin_text, read_err := read_stdin()
			if read_err != nil do return fmt.aprintf("reading stdin: %v", read_err)

			text = stdin_text
		}
		if db_err := db.theme_set_guidelines(theme.id, clean_guidelines(text)); db_err != nil {
			return cli_db_error(db_err)
		}
		return ""

	case "theme delete":
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		theme, err := cli_theme_of(args.positional[0])
		if err != "" do return err

		if db_err := db.theme_delete(theme.id); db_err != nil do return cli_db_error(db_err)
		return ""

	case "theme use":
		if err := cli_need(args, 2, command); err != "" {
			return err
		}

		project, err := cli_project(args, 0)
		if err != "" do return err
		if err = cli_has_project(project); err != "" do return err

		wanted := cli_join(args.positional[1:])
		if strings.equal_fold(wanted, "none") {
			if db_err := db.project_set_theme(project, 0); db_err != nil do return cli_db_error(db_err)
			if db_err := db.project_touch(project); db_err != nil do return cli_db_error(db_err)
			return ""
		}

		theme, found := cli_find_theme(wanted)
		if !found {
			preset, is_preset := cli_preset(wanted)
			if !is_preset {
				return fmt.aprintf("no theme %q (theme list lists them)", wanted)
			}

			vars, _ := design.theme_from_css(preset.css)
			created, create_err := db.theme_create(
				preset.name,
				cli_db_vars(vars),
				PRESET_GUIDELINES,
			)
			if create_err != nil do return cli_db_error(create_err)
			theme.id = created
			fmt.printfln("theme %d %q", theme.id, preset.name)
		}
		if db_err := db.project_set_theme(project, theme.id); db_err != nil do return cli_db_error(db_err)
		if db_err := db.project_touch(project); db_err != nil do return cli_db_error(db_err)
		return ""
	}

	return fmt.aprintf("unknown command %q", command)
}

cli_find_theme :: proc(wanted: string) -> (db.Theme_Row, bool) {
	wanted := strings.trim_space(wanted)
	if id, ok := strconv.parse_i64_of_base(wanted, 10); ok {
		theme, err := db.theme_get(id)
		return theme, err == nil
	}

	theme, err := db.theme_named(wanted)
	return theme, err == nil
}

cli_preset :: proc(wanted: string) -> (Preset, bool) {
	for preset in PRESETS {
		if strings.equal_fold(preset.name, strings.trim_space(wanted)) {
			return preset, true
		}
	}
	return {}, false
}

cli_theme_of :: proc(wanted: string) -> (db.Theme_Row, string) {
	theme, found := cli_find_theme(wanted)
	if !found {
		if _, is_preset := cli_preset(wanted); is_preset {
			return {}, fmt.aprintf("%s is a preset: theme duplicate %s NAME makes a theme to change", wanted, wanted)
		}

		return {}, fmt.aprintf("no theme %q (theme list lists them)", wanted)
	}
	return theme, ""
}

cli_theme_vars :: proc(wanted: string) -> (map[string]design.Theme_Var, string) {
	if theme, found := cli_find_theme(wanted); found {
		values, err := db.theme_vars(theme.id)
		if err != nil do return nil, cli_db_error(err)

		vars := make(map[string]design.Theme_Var)
		for value in values {
			vars[value.name] = {value.light, value.dark}
		}
		return vars, ""
	}
	if preset, is_preset := cli_preset(wanted); is_preset {
		vars, _ := design.theme_from_css(preset.css)
		return vars, ""
	}
	return nil, fmt.aprintf("no theme %q (theme list lists them)", wanted)
}

cli_theme_guidelines :: proc(wanted: string) -> string {
	if theme, found := cli_find_theme(wanted); found {
		return theme.guidelines
	}
	if _, is_preset := cli_preset(wanted); is_preset {
		return PRESET_GUIDELINES
	}

	return ""
}

clean_guidelines :: proc(text: string, allocator := context.temp_allocator) -> string {
	lines := make([dynamic]string, allocator)
	for line in strings.split_lines(text, allocator) {
		trimmed := strings.trim_space(strings.trim_left(strings.trim_space(line), "-·*•"))
		if trimmed != "" do append(&lines, trimmed)
	}
	return strings.join(lines[:], "\n", allocator)
}

cli_theme_create :: proc(
	name: string,
	vars: map[string]design.Theme_Var,
	guidelines := "",
) -> string {
	name := strings.trim_space(name)
	if err := cli_theme_name_free(name, 0); err != "" {
		return err
	}

	for var_name, value in vars {
		if err := cli_theme_value({var_name, value.light, value.dark}); err != "" {
			return err
		}
	}

	id, err := db.theme_create(name, cli_db_vars(vars), guidelines)
	if err != nil do return cli_db_error(err)
	fmt.printfln("theme %d %q", id, name)
	return ""
}

cli_theme_name_free :: proc(name: string, own: i64) -> string {
	if name == "" {
		return "a theme needs a name"
	}
	if strings.equal_fold(name, "none") {
		return "none means no theme: pick another name"
	}
	if other, err := db.theme_named(name); err == nil && other.id != own {
		return fmt.aprintf("theme %d is already called %q", other.id, other.name)
	}
	if _, is_preset := cli_preset(name); is_preset {
		// A theme made from a preset has its name, and may change its case.
		theme, err := db.theme_get(own)
		if err != nil || !strings.equal_fold(theme.name, name) {
			return fmt.aprintf("%s is a preset's name: pick another", name)
		}
	}

	return ""
}

cli_theme_value :: proc(value: db.Theme_Var) -> string {
	if value.name == "" || strings.contains_any(value.name, " :;{}()") {
		return fmt.aprintf("%q is not a variable name, such as primary or radius", value.name)
	}
	if value.light == "" {
		return fmt.aprintf("--%s needs a value", value.name)
	}
	if strings.contains_any(value.light, ";{}") || strings.contains_any(value.dark, ";{}") {
		return fmt.aprintf("--%s: a value can't hold %s", value.name, "; { or }")
	}

	return ""
}

cli_db_vars :: proc(vars: map[string]design.Theme_Var) -> []db.Theme_Var {
	out := make([dynamic]db.Theme_Var, 0, len(vars))
	for name, value in vars {
		append(&out, db.Theme_Var{name, value.light, value.dark})
	}
	return out[:]
}

cli_warn_fixed_colours :: proc(styles: []string, designs: ^Designs, frame: ^Design) {
	vars := designs.library.theme
	if vars == nil do return

	dark := frame.doc.dark
	found := make([dynamic]string, context.temp_allocator)
	tokens := make([dynamic]string, context.temp_allocator)
	for style in styles {
		for literal in design.colour_literals(style, context.temp_allocator) {
			if slice.contains(found[:], literal) {
				continue
			}

			color, ok := design.parse_color(literal)
			if !ok || color.a == 0 {
				continue
			}

			append(&found, literal)
			append(&tokens, fmt.tprintf("var(--%s)", nearest_token(vars, color, dark)))
		}
	}
	if len(found) == 0 do return

	noun := "fixed colours"
	if len(found) == 1 do noun = "fixed colour"

	fmt.printfln(
		"warning: %d %s, %s: use %s",
		len(found),
		noun,
		cli_and(found[:]),
		cli_and(tokens[:]),
	)
}

cli_and :: proc(items: []string) -> string {
	switch len(items) {
	case 0:
		return ""
	case 1:
		return items[0]
	}
	return fmt.tprintf(
		"%s and %s",
		strings.join(items[:len(items) - 1], ", ", context.temp_allocator),
		items[len(items) - 1],
	)
}

nearest_token :: proc(vars: ^design.Theme, color: design.Color, dark: bool) -> string {
	best := ""
	best_distance := max(int)
	for group in TOKEN_GROUPS {
		for name in group.names {
			token, ok := design.theme_color(vars, name, dark)
			if !ok do continue

			red_diff := int(token.r) - int(color.r)
			green_diff := int(token.g) - int(color.g)
			blue_diff := int(token.b) - int(color.b)
			distance := red_diff * red_diff + green_diff * green_diff + blue_diff * blue_diff
			if distance < best_distance {
				best_distance = distance
				best = name
			}
		}
	}
	return best
}
