package design

import "core:fmt"
import "core:slice"
import "core:strings"

Theme :: struct {
	name: string,
	vars: map[string]Theme_Var,
}

Theme_Var :: struct {
	light, dark: string,
}

DERIVED_RADII := [?][2]string {
	{"radius-sm", "calc(var(--radius) - 4px)"},
	{"radius-md", "calc(var(--radius) - 2px)"},
	{"radius-lg", "var(--radius)"},
	{"radius-xl", "calc(var(--radius) + 4px)"},
}

theme_value :: proc(theme: ^Theme, name: string, dark: bool) -> (string, bool) {
	if theme == nil do return "", false

	bare := strings.trim_prefix(name, "--")
	value, ok := theme.vars[bare]
	if !ok {
		for derived in DERIVED_RADII {
			if derived[0] == bare && "radius" in theme.vars {
				return derived[1], true
			}
		}
		return "", false
	}
	if dark && value.dark != "" {
		return value.dark, true
	}

	return value.light, true
}

theme_font :: proc(theme: ^Theme, name: string, dark: bool) -> (string, bool) {
	value, found := theme_value(theme, name, dark)
	if !found do return "", false

	resolved, _, ok := substitute_vars(value, theme, dark)
	if !ok do return "", false

	for part in split_top(resolved, ',') {
		family := strings.trim(strings.trim_space(part), `"'`)
		if font, known := lookup_font(family); known {
			return font.family, true
		}
	}
	return "", false
}

theme_names :: proc(theme: ^Theme, allocator := context.allocator) -> []string {
	if theme == nil do return nil

	names := make([dynamic]string, 0, len(theme.vars), allocator)
	for name in theme.vars {
		append(&names, name)
	}
	slice.sort(names[:])

	return names[:]
}

theme_from_css :: proc(
	css: string,
	allocator := context.allocator,
) -> (
	map[string]Theme_Var,
	string,
) {
	context.allocator = allocator
	vars := make(map[string]Theme_Var)
	rest := strip_comments(css)

	for {
		open := strings.index_byte(rest, '{')
		if open < 0 do break

		selector := strings.trim_space(rest[:open])
		if at := strings.last_index_any(selector, "};"); at >= 0 {
			selector = strings.trim_space(selector[at + 1:])
		}
		if strings.has_prefix(selector, "@layer") || strings.has_prefix(selector, "@media") {
			rest = rest[open + 1:]
			continue
		}
		close := strings.index_byte(rest[open:], '}')
		if close < 0 {
			return vars, "a { has no }"
		}

		body := rest[open + 1:open + close]
		rest = rest[open + close + 1:]

		dark := false
		switch selector {
		case ":root", ":host", "html":
		case ".dark", ":root.dark", "html.dark", "[data-theme=\"dark\"]", ".dark :root":
			dark = true
		case:
			continue
		}

		for decl in parse_style_attr(body) {
			if !strings.has_prefix(decl.prop, "--") || decl.value == "" {
				continue
			}

			name := strings.clone(decl.prop[2:])
			value := vars[name]
			if dark {
				value.dark = strings.clone(decl.value)
			} else {
				value.light = strings.clone(decl.value)
			}
			vars[name] = value
		}
	}

	if len(vars) == 0 do return vars, "no --variables in :root or .dark"

	for name, value in vars {
		if value.light == "" {
			return vars, fmt.aprintf("--%s has a dark value but no light one", name)
		}
	}

	return vars, ""
}

theme_css :: proc(theme: ^Theme, allocator := context.allocator) -> string {
	builder := strings.builder_make(allocator)
	names := theme_names(theme, context.temp_allocator)

	strings.write_string(&builder, ":root {\n")
	for name in names {
		fmt.sbprintf(&builder, "  --%s: %s;\n", name, theme.vars[name].light)
	}
	strings.write_string(&builder, "}\n\n.dark {\n")
	for name in names {
		if dark := theme.vars[name].dark; dark != "" {
			fmt.sbprintf(&builder, "  --%s: %s;\n", name, dark)
		}
	}
	strings.write_string(&builder, "}\n")

	return strings.to_string(builder)
}

set_mode :: proc(doc: Document, dark: bool) -> (Document, string) {
	if doc.source == "" do return {}, "the frame has no source"

	span := doc.root.at
	tag := doc.source[span.start:span.open_end]
	moded := tag_remove(tag, "data-mode")
	if dark do moded = tag_set(moded, "data-mode", "dark")
	source := splice(doc.source, span.start, span.open_end, moded)

	return reloaded(doc, source, doc.next_id)
}

style_declared :: proc(doc: Document, id: string, props: ..string) -> string {
	if doc.source == "" || doc.root == nil {
		return ""
	}

	node := find_node(doc.root, id)
	if node == nil do return ""

	span := base_of(node).at
	if span.open_end <= span.start || span.open_end > len(doc.source) {
		return ""
	}

	style, ok := tag_value(doc.source[span.start:span.open_end], "style")
	if !ok do return ""

	decls := parse_style_attr(style)
	for i := len(decls) - 1; i >= 0; i -= 1 {
		for prop in props {
			if decls[i].prop == prop {
				return decls[i].value
			}
		}
	}

	return ""
}

// style_decls is what the style of id declares of prop and its longhands, in order, less what a later
// declaration takes the place of: set again, in any order, they draw the same.
style_decls :: proc(doc: Document, id, prop: string) -> [dynamic]Decl {
	decls := make([dynamic]Decl)
	if doc.source == "" || doc.root == nil {
		return decls
	}

	node := find_node(doc.root, id)
	if node == nil do return decls

	span := base_of(node).at
	if span.open_end <= span.start || span.open_end > len(doc.source) {
		return decls
	}

	style, ok := tag_value(doc.source[span.start:span.open_end], "style")
	if !ok do return decls

	covered := removed_by(prop)
	append(&covered, prop)
	for decl in parse_style_attr(html_unescape(style, true)) {
		if !slice.contains(covered[:], decl.prop) do continue

		replaced := removed_by(decl.prop)
		append(&replaced, decl.prop)
		for i := len(decls) - 1; i >= 0; i -= 1 {
			if slice.contains(replaced[:], decls[i].prop) do ordered_remove(&decls, i)
		}
		append(&decls, decl)
	}

	return decls
}

style_token :: proc(doc: Document, id: string, props: ..string) -> string {
	value := style_declared(doc, id, ..props)
	start := strings.index(value, "var(--")
	if start < 0 do return ""

	name := value[start + 6:]
	end := strings.index_any(name, ",) ")
	if end < 0 do return ""

	return name[:end]
}

theme_color :: proc(theme: ^Theme, name: string, dark: bool) -> (Color, bool) {
	value, found := theme_value(theme, name, dark)
	if !found do return {}, false

	resolved, _, ok := substitute_vars(value, theme, dark)
	if !ok do return {}, false

	return parse_color(strings.trim_space(resolved))
}

style_attrs :: proc(html: string, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	rest := html
	for {
		at := strings.index(rest, "style=")
		if at < 0 || at + 7 > len(rest) {
			break
		}

		quote := rest[at + 6]
		rest = rest[at + 7:]
		if quote != '"' && quote != '\'' {
			continue
		}

		end := strings.index_byte(rest, quote)
		if end < 0 do break

		append(&out, rest[:end])
		rest = rest[end + 1:]
	}
	return out[:]
}

COLOUR_FUNCTIONS :: [?]string{"rgb(", "rgba(", "hsl(", "hsla(", "oklch(", "oklab(", "lab(", "lch("}

colour_literals :: proc(style: string, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	// Only ASCII is lowercased, so that offsets are the same in both.
	lowered_bytes := make([]u8, len(style), context.temp_allocator)
	for i in 0 ..< len(style) {
		lowered_bytes[i] = ascii_lower(style[i])
	}
	lowered := string(lowered_bytes)
	i := 0
	for i < len(lowered) {
		c := lowered[i]
		if c == '#' {
			end := i + 1
			for end < len(lowered) && is_hex_digit(lowered[end]) {
				end += 1
			}
			count := end - i - 1
			if count == 3 || count == 4 || count == 6 || count == 8 {
				append(&out, style[i:end])
			}
			i = end
			continue
		}
		matched := false
		for function in COLOUR_FUNCTIONS {
			if strings.has_prefix(lowered[i:], function) &&
			   (i == 0 || !is_name_char(lowered[i - 1])) {
				close := strings.index_byte(lowered[i:], ')')
				if close < 0 do break

				inner := lowered[i + len(function):i + close]
				if !strings.contains(inner, "var(") {
					append(&out, style[i:i + close + 1])
				}
				i += close + 1
				matched = true
				break
			}
		}
		if !matched do i += 1
	}
	return out[:]
}

@(private = "file")
is_hex_digit :: proc(c: u8) -> bool {
	return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
}

@(private = "file")
is_name_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
}
