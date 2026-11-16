package design

import "core:slice"

// new_theme keys vars; no variables key as "", as frames stored before themes are.
new_theme :: proc(vars: map[string]string) -> Theme {
	if len(vars) == 0 do return {}
	// FNV-1a 64, as Go's hash/fnv, written in base 36 as strconv.FormatUint.
	h: u64 = 0xcbf29ce484222325
	names := sorted_keys(vars)
	for name in names {
		for c in transmute([]byte)concat(name, ":", vars[name], ";") {
			h ~= u64(c)
			h *= 0x100000001b3
		}
	}
	return Theme{vars = vars, key = base36(h)}
}

base36 :: proc(v: u64) -> string {
	DIGITS := "0123456789abcdefghijklmnopqrstuvwxyz"
	if v == 0 do return "0"
	buf: [16]byte
	i := len(buf)
	v := v
	for v > 0 {
		i -= 1
		buf[i] = DIGITS[v % 36]
		v /= 36
	}
	return string(slice.clone(buf[i:]))
}

// load_frame is a stored frame as the canvas gets it: decoded and in theme t, with the stored
// JSON encoded again when the theme changed the document.
load_frame :: proc(stored: string, t: Theme) -> (Document, string, string) {
	stored := stored
	decoded, err := decode(stored)
	if err != "" do return {}, "", err
	doc := themed(decoded, t)
	if doc.theme_key != decoded.theme_key || !root_text_equal(doc.root_text, decoded.root_text) {
		if encoded, eerr := encode(doc); eerr == "" do stored = encoded
	}
	return doc, stored, ""
}

root_text_equal :: proc(a, b: Root_Text) -> bool {
	return a.font_family == b.font_family && maybe_equal(a.color, b.color)
}

// themed is doc worked on in theme t: layers resolved against another theme resolve again, and
// text that sets no font or colour takes the theme's.
themed :: proc(doc: Document, t: Theme) -> Document {
	doc := doc
	doc.theme = t
	text := theme_text(t.vars)
	if doc.theme_key == t.key && root_text_equal(doc.root_text, text) do return doc

	// Before retheme, which resolves layers against the new defaults.
	if !root_text_equal(doc.root_text, text) {
		root := clone_node(doc.root).(^Box)
		propagate_text({root}, root_inherited(doc.root_text), root_inherited(text))
		doc.root, doc.root_text = root, text
	}
	if doc.theme_key != t.key do doc = retheme(doc)
	doc.theme_key = t.key
	return doc
}

// theme_text is the default font and text colour of a theme's variables.
theme_text :: proc(vars: map[string]string) -> Root_Text {
	rt: Root_Text
	if value, _, ok := substitute_vars("var(--font-sans)", vars); ok {
		family, found := pick_family(value, discard_scope())
		if found && family != DEFAULT_TYPOGRAPHY.font_family do rt.font_family = family
	}
	if value, _, ok := substitute_vars("var(--foreground)", vars); ok {
		color, found := parse_color(lower(trim_space(value)))
		if found && color != BLACK do rt.color = color
	}
	return rt
}

// retheme resolves every layer's var() again against doc.theme, parents first so the text
// styles they pass down follow.
retheme :: proc(doc: Document) -> Document {
	ids: [dynamic]string
	for v in all_nodes(doc.root) do if len(base_of(v.node).vars) > 0 do append(&ids, base_of(v.node).id)
	if len(ids) == 0 do return doc
	out, _, err := update_styles(doc, ids[:], {}, false)
	if err != "" do return doc
	out.theme_key = doc.theme.key
	return out
}

// resized resolves again the layers written in viewport units, after the frame's size changed.
resized :: proc(doc: Document) -> Document {
	ids: [dynamic]string
	for v in all_nodes(doc.root) {
		for _, value in base_of(v.node).vars {
			if has_viewport_unit(value) {
				append(&ids, base_of(v.node).id)
				break
			}
		}
	}
	if len(ids) == 0 do return doc
	out, _, err := update_styles(doc, ids[:], {}, false)
	if err != "" do return doc
	return out
}

// has_vars reports a document with layers styled with var().
has_vars :: proc(doc: Document) -> bool {
	for v in all_nodes(doc.root) do if len(base_of(v.node).vars) > 0 do return true
	return false
}
