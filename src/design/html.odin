#+feature dynamic-literals
package design

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// An HTML5 fragment parser and renderer that follows golang.org/x/net/html, which the Go
// engine used, so documents parse to the same trees. It parses as inside <body>; tables,
// templates and selects are simplified, since the design engine rejects them anyway.

Html_Type :: enum u8 {
	Text,
	Element,
	Comment,
	Doctype,
	Marker,
}

Html_Attr :: struct {
	namespace, key, val: string,
}

Html_Node :: struct {
	type:                                                        Html_Type,
	data, namespace:                                             string,
	attrs:                                                       [dynamic]Html_Attr,
	parent, first_child, last_child, prev_sibling, next_sibling: ^Html_Node,
	src:                                                         Src,
}

html_append_child :: proc(n, c: ^Html_Node) {
	last := n.last_child
	if last != nil do last.next_sibling = c
	else do n.first_child = c
	n.last_child = c
	c.parent = n
	c.prev_sibling = last
}

html_remove_child :: proc(n, c: ^Html_Node) {
	if c.prev_sibling != nil do c.prev_sibling.next_sibling = c.next_sibling
	else do n.first_child = c.next_sibling
	if c.next_sibling != nil do c.next_sibling.prev_sibling = c.prev_sibling
	else do n.last_child = c.prev_sibling
	c.parent, c.prev_sibling, c.next_sibling = nil, nil, nil
}

html_clone :: proc(n: ^Html_Node) -> ^Html_Node {
	c := new(Html_Node)
	c.type, c.data, c.namespace = n.type, n.data, n.namespace
	for a in n.attrs do append(&c.attrs, a)
	return c
}

html_attr :: proc(el: ^Html_Node, name: string) -> (string, bool) {
	for a in el.attrs do if a.namespace == "" && a.key == name do return a.val, true
	return "", false
}

// html_is_atom reports whether name is a tag or attribute name HTML knows.
html_is_atom :: proc(name: string) -> bool {
	_, found := slice.binary_search(HTML_ATOMS[:], name)
	return found
}

// Tokenizer.

@(private = "file")
Tok_Type :: enum u8 {
	Error,
	Text,
	Start_Tag,
	End_Tag,
	Self_Closing,
	Comment,
	Doctype,
}

@(private = "file")
Span :: struct {
	start, end: int,
}

@(private = "file")
Tokenizer :: struct {
	buf:                                   string,
	err:                                   bool,
	raw, data:                             Span,
	tt:                                    Tok_Type,
	pending:                               [2]Span,
	attr:                                  [dynamic][2]Span,
	attr_names:                            map[string]bool,
	dup_attr:                              string,
	raw_tag:                               string,
	text_is_raw, convert_nul, allow_cdata: bool,
}

@(private = "file")
Token :: struct {
	type:  Tok_Type,
	data:  string,
	attrs: [dynamic]Html_Attr,
}

@(private = "file")
read_byte :: proc(z: ^Tokenizer) -> byte {
	if z.raw.end >= len(z.buf) {
		z.err = true
		return 0
	}
	x := z.buf[z.raw.end]
	z.raw.end += 1
	return x
}

@(private = "file")
skip_white_space :: proc(z: ^Tokenizer) {
	if z.err do return
	for {
		c := read_byte(z)
		if z.err do return
		switch c {
		case ' ', '\n', '\r', '\t', '\f':
		case:
			z.raw.end -= 1
			return
		}
	}
}

@(private = "file")
read_raw_or_rcdata :: proc(z: ^Tokenizer) {
	loop: for {
		c := read_byte(z)
		if z.err do break
		if c != '<' do continue
		c = read_byte(z)
		if z.err do break
		if c != '/' {
			z.raw.end -= 1
			continue
		}
		if read_raw_end_tag(z) || z.err do break loop
	}

	z.data.end = z.raw.end
	// A textarea's or title's RCDATA can contain escaped entities.
	z.text_is_raw = z.raw_tag != "textarea" && z.raw_tag != "title"
	z.raw_tag = ""
}

@(private = "file")
read_raw_end_tag :: proc(z: ^Tokenizer) -> bool {
	for i in 0 ..< len(z.raw_tag) {
		c := read_byte(z)
		if z.err do return false
		if c != z.raw_tag[i] && c != z.raw_tag[i] - ('a' - 'A') {
			z.raw.end -= 1
			return false
		}
	}

	c := read_byte(z)
	if z.err do return false
	switch c {
	case ' ', '\n', '\r', '\t', '\f', '/', '>':
		z.raw.end -= 3 + len(z.raw_tag)
		return true
	}

	z.raw.end -= 1
	return false
}

@(private = "file")
read_comment :: proc(z: ^Tokenizer) {
	z.data.start = z.raw.end
	defer if z.data.end < z.data.start do z.data.end = z.data.start
	dash_count := 0
	beginning := true

	for {
		c := read_byte(z)
		if z.err {
			z.data.end = abrupt_comment_data_end(z)
			return
		}

		switch c {
		case '-':
			dash_count += 1
			continue

		case '>':
			if dash_count >= 2 || beginning {
				z.data.end = z.raw.end - len("-->")
				return
			}

		case '!':
			if dash_count >= 2 {
				c = read_byte(z)
				if z.err {
					z.data.end = abrupt_comment_data_end(z)
					return
				} else if c == '>' {
					z.data.end = z.raw.end - len("--!>")
					return
				} else if c == '-' {
					dash_count = 1
					beginning = false
					continue
				}
			}
		}

		dash_count = 0
		beginning = false
	}
}

@(private = "file")
abrupt_comment_data_end :: proc(z: ^Tokenizer) -> int {
	raw := z.buf[z.raw.start:z.raw.end]
	if len(raw) >= 4 {
		raw = raw[4:]
		if strings.has_suffix(raw, "--!") do return z.raw.end - 3
		if strings.has_suffix(raw, "--") do return z.raw.end - 2
		if strings.has_suffix(raw, "-") do return z.raw.end - 1
	}

	return z.raw.end
}

@(private = "file")
read_until_close_angle :: proc(z: ^Tokenizer) {
	z.data.start = z.raw.end

	for {
		c := read_byte(z)
		if z.err {
			z.data.end = z.raw.end
			return
		}
		if c == '>' {
			z.data.end = z.raw.end - 1
			return
		}
	}
}

@(private = "file")
read_markup_declaration :: proc(z: ^Tokenizer) -> Tok_Type {
	z.data.start = z.raw.end
	c: [2]byte

	for i in 0 ..< 2 {
		c[i] = read_byte(z)
		if z.err {
			z.data.end = z.raw.end
			if i == 1 && c[0] == '>' do z.data.end -= 1
			return .Comment
		}
	}

	if c[0] == '-' && c[1] == '-' {
		read_comment(z)
		return .Comment
	}

	z.raw.end -= 2
	if read_doctype(z) do return .Doctype
	if z.allow_cdata && read_cdata(z) {
		z.convert_nul = true
		return .Text
	}

	read_until_close_angle(z)
	return .Comment
}

@(private = "file")
read_doctype :: proc(z: ^Tokenizer) -> bool {
	S := "DOCTYPE"

	for i in 0 ..< len(S) {
		c := read_byte(z)
		if z.err {
			// At the end of input the declaration is read again as a comment.
			z.raw.end = z.data.start
			z.err = false
			return false
		}

		if c != S[i] && c != S[i] + ('a' - 'A') {
			z.raw.end = z.data.start
			return false
		}
	}

	skip_white_space(z)
	if z.err {
		z.data.start = z.raw.end
		z.data.end = z.raw.end
		return true
	}

	read_until_close_angle(z)
	return true
}

@(private = "file")
read_cdata :: proc(z: ^Tokenizer) -> bool {
	S := "[CDATA["

	for i in 0 ..< len(S) {
		c := read_byte(z)
		if z.err {
			z.raw.end = z.data.start
			z.err = false
			return false
		}
		if c != S[i] {
			z.raw.end = z.data.start
			return false
		}
	}

	z.data.start = z.raw.end
	brackets := 0

	for {
		c := read_byte(z)
		if z.err {
			z.data.end = z.raw.end
			return true
		}
		switch c {
		case ']':
			brackets += 1

		case '>':
			if brackets >= 2 {
				z.data.end = z.raw.end - len("]]>")
				return true
			}
			brackets = 0

		case:
			brackets = 0
		}
	}
}

@(private = "file")
RAW_TAGS := [?]string {
	"iframe",
	"noembed",
	"noframes",
	"noscript",
	"plaintext",
	"script",
	"style",
	"textarea",
	"title",
	"xmp",
}

@(private = "file")
read_start_tag :: proc(z: ^Tokenizer) -> Tok_Type {
	read_tag(z, true)
	if z.err do return .Error

	name := lower(z.buf[z.data.start:z.data.end])
	for t in RAW_TAGS do if name == t do z.raw_tag = t

	n := len(z.attr)
	if !z.err && z.buf[z.raw.end - 2] == '/' && (n == 0 || z.raw.end - 2 != z.attr[n - 1][1].end - 1) do return .Self_Closing
	return .Start_Tag
}

@(private = "file")
read_tag :: proc(z: ^Tokenizer, save_attr: bool) {
	clear(&z.attr)
	clear(&z.attr_names)
	z.dup_attr = ""
	read_tag_name(z)
	skip_white_space(z)
	if z.err do return

	for {
		c := read_byte(z)
		if z.err || c == '>' do break
		z.raw.end -= 1
		read_tag_attr_key(z)
		read_tag_attr_val(z)
		key := lower(z.buf[z.pending[0].start:z.pending[0].end])
		if save_attr && z.pending[0].start != z.pending[0].end {
			if z.attr_names[key] {
				if z.dup_attr == "" do z.dup_attr = key
			} else {
				append(&z.attr, z.pending)
				z.attr_names[key] = true
			}
		}
		skip_white_space(z)
		if z.err do break
	}
}

@(private = "file")
read_tag_name :: proc(z: ^Tokenizer) {
	z.data.start = z.raw.end - 1
	for {
		c := read_byte(z)
		if z.err {
			z.data.end = z.raw.end
			return
		}
		switch c {
		case ' ', '\n', '\r', '\t', '\f':
			z.data.end = z.raw.end - 1
			return
		case '/', '>':
			z.raw.end -= 1
			z.data.end = z.raw.end
			return
		}
	}
}

@(private = "file")
read_tag_attr_key :: proc(z: ^Tokenizer) {
	z.pending[0].start = z.raw.end
	for {
		c := read_byte(z)
		if z.err {
			z.pending[0].end = z.raw.end
			return
		}
		switch c {
		case '=':
			if z.pending[0].start + 1 == z.raw.end do continue
			fallthrough
		case ' ', '\n', '\r', '\t', '\f', '/', '>':
			z.raw.end -= 1
			z.pending[0].end = z.raw.end
			return
		}
	}
}

@(private = "file")
read_tag_attr_val :: proc(z: ^Tokenizer) {
	z.pending[1] = {z.raw.end, z.raw.end}
	skip_white_space(z)
	if z.err do return

	c := read_byte(z)
	if z.err do return
	if c == '/' do return

	if c != '=' {
		z.raw.end -= 1
		return
	}

	skip_white_space(z)
	if z.err do return
	quote := read_byte(z)
	if z.err do return

	switch quote {
	case '>':
		z.raw.end -= 1

	case '\'', '"':
		z.pending[1].start = z.raw.end
		for {
			c = read_byte(z)
			if z.err {
				z.pending[1].end = z.raw.end
				return
			}
			if c == quote {
				z.pending[1].end = z.raw.end - 1
				return
			}
		}

	case:
		z.pending[1].start = z.raw.end - 1
		for {
			c = read_byte(z)
			if z.err {
				z.pending[1].end = z.raw.end
				return
			}
			switch c {
			case ' ', '\n', '\r', '\t', '\f':
				z.pending[1].end = z.raw.end - 1
				return
			case '>':
				z.raw.end -= 1
				z.pending[1].end = z.raw.end
				return
			}
		}
	}
}

@(private = "file")
next :: proc(z: ^Tokenizer) -> Tok_Type {
	z.raw.start = z.raw.end
	z.data = {z.raw.end, z.raw.end}

	if z.err {
		z.tt = .Error
		return z.tt
	}

	if z.raw_tag != "" {
		if z.raw_tag == "plaintext" {
			for !z.err do read_byte(z)
			z.data.end = z.raw.end
			z.text_is_raw = true
		} else {
			read_raw_or_rcdata(z)
		}
		if z.data.end > z.data.start {
			z.tt = .Text
			z.convert_nul = true
			return z.tt
		}
	}
	z.text_is_raw = false
	z.convert_nul = false

	loop: for {
		c := read_byte(z)
		if z.err do break
		if c != '<' do continue
		c = read_byte(z)
		if z.err do break

		token_type: Tok_Type
		switch {
		case 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z':
			token_type = .Start_Tag
		case c == '/':
			token_type = .End_Tag
		case c == '!' || c == '?':
			token_type = .Comment
		case:
			z.raw.end -= 1
			continue
		}

		if x := z.raw.end - 2; z.raw.start < x {
			z.raw.end = x
			z.data.end = x
			z.tt = .Text
			return z.tt
		}

		#partial switch token_type {
		case .Start_Tag:
			z.tt = read_start_tag(z)
			return z.tt
		case .End_Tag:
			c = read_byte(z)
			if z.err do break loop
			if c == '>' {
				z.tt = .Comment
				return z.tt
			}

			if 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z' {
				read_tag(z, false)
				z.tt = .Error if z.err else .End_Tag
				return z.tt
			}

			z.raw.end -= 1
			read_until_close_angle(z)
			z.tt = .Comment
			return z.tt
		case .Comment:
			if c == '!' {
				z.tt = read_markup_declaration(z)
				return z.tt
			}
			z.raw.end -= 1
			read_until_close_angle(z)
			z.tt = .Comment
			return z.tt
		}
	}

	if z.raw.start < z.raw.end {
		z.data.end = z.raw.end
		z.tt = .Text
		return z.tt
	}

	z.tt = .Error
	return z.tt
}

@(private = "file")
token :: proc(z: ^Tokenizer) -> Token {
	t := Token {
		type = z.tt,
	}

	#partial switch z.tt {
	case .Text, .Comment, .Doctype:
		s := convert_newlines(z.buf[z.data.start:z.data.end])
		if (z.convert_nul || z.tt == .Comment) && strings.index_byte(s, 0) >= 0 do s = replace_nul(s)
		if !z.text_is_raw do s = html_unescape(s, false)
		t.data = s

	case .Start_Tag, .Self_Closing, .End_Tag:
		t.data = lower(replace_nul(z.buf[z.data.start:z.data.end]))
		if z.tt != .End_Tag && len(z.attr) > 0 {
			t.attrs = make([dynamic]Html_Attr, 0, len(z.attr))
			for a in z.attr {
				key := lower(replace_nul(z.buf[a[0].start:a[0].end]))
				val := replace_nul(z.buf[a[1].start:a[1].end])
				append(&t.attrs, Html_Attr{key = key, val = html_unescape(convert_newlines(val), true)})
			}
		}
	}
	return t
}

@(private = "file")
convert_newlines :: proc(s: string) -> string {
	if strings.index_byte(s, '\r') < 0 do return s

	b := strings.builder_make()
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\r' {
			strings.write_byte(&b, s[i])
			continue
		}
		if i + 1 < len(s) && s[i + 1] == '\n' do i += 1
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(private = "file")
LONGEST_ENTITY_WITHOUT_SEMICOLON :: 6

@(private = "file")
lookup_entity :: proc(name: string) -> (Html_Entity, bool) {
	i, found := slice.binary_search_by(HTML_ENTITIES[:], name, proc(e: Html_Entity, k: string) -> slice.Ordering {
		return slice.Ordering(strings.compare(e.name, k))
	})
	if !found do return {}, false
	return HTML_ENTITIES[i], true
}

@(private = "file")
unescape_entity :: proc(s: string, attribute: bool) -> (rune, rune, int) {
	i := 1
	if len(s) <= 1 do return '&', 0, 1

	if s[i] == '#' {
		if len(s) <= 2 do return '&', 0, 1
		i += 1
		c := s[i]
		hex := false

		if c == 'x' || c == 'X' {
			hex = true
			i += 1
		}

		i0 := i
		x: rune
		loop: for i < len(s) {
			c = s[i]
			d, mult: rune
			switch {
			case '0' <= c && c <= '9':
				d = rune(c) - '0'
			case hex && 'a' <= c && c <= 'f':
				d = rune(c) - 'a' + 10
			case hex && 'A' <= c && c <= 'F':
				d = rune(c) - 'A' + 10
			case:
				break loop
			}

			mult = 16 if hex else 10
			if x <= 0x10FFFF do x = mult * x + d
			i += 1
		}

		if i == i0 do return '&', 0, 1
		if i < len(s) && s[i] == ';' do i += 1

		if 0x80 <= x && x <= 0x9F {
			x = HTML_REPLACEMENTS[x - 0x80]
		} else if x == 0 || (0xD800 <= x && x <= 0xDFFF) || x > 0x10FFFF {
			x = utf8.RUNE_ERROR
		}
		return x, 0, i
	}

	for i < len(s) {
		c := s[i]
		i += 1
		if 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z' || '0' <= c && c <= '9' do continue
		if c != ';' do i -= 1
		break
	}

	name := s[1:i]
	if name == "" {
	} else if attribute && name[len(name) - 1] != ';' && len(s) > i && s[i] == '=' {
	} else if e, ok := lookup_entity(name); ok {
		return e.a, e.b, i
	} else if !attribute {
		for j := min(len(name) - 1, LONGEST_ENTITY_WITHOUT_SEMICOLON); j > 1; j -= 1 {
			if e2, ok2 := lookup_entity(name[:j]); ok2 && e2.b == 0 do return e2.a, 0, j + 1
		}
	}

	return '&', 0, 1
}

html_unescape :: proc(s: string, attribute: bool) -> string {
	first := strings.index_byte(s, '&')
	if first < 0 do return s
	b := strings.builder_make()
	strings.write_string(&b, s[:first])

	src := first
	for src < len(s) {
		if s[src] != '&' {
			strings.write_byte(&b, s[src])
			src += 1
			continue
		}

		r1, r2, n := unescape_entity(s[src:], attribute)
		strings.write_rune(&b, r1)
		if r2 != 0 do strings.write_rune(&b, r2)
		src += n
	}
	return strings.to_string(b)
}

// Tree construction.

@(private = "file")
Mode :: enum u8 {
	In_Body,
	Text,
}

@(private = "file")
Parser :: struct {
	z:            Tokenizer,
	tok:          Token,
	doc:          ^Html_Node,
	oe, afe:      [dynamic]^Html_Node,
	mode:         Mode,
	self_closing: bool,
	form:         ^Html_Node,
}

@(private = "file")
scope_marker := Html_Node {
	type = .Marker,
}

@(private = "file")
Scope :: enum u8 {
	Default,
	List_Item,
	Button,
	Table,
}

@(private = "file")
top :: proc(p: ^Parser) -> ^Html_Node {
	if len(p.oe) > 0 do return p.oe[len(p.oe) - 1]
	return p.doc
}

@(private = "file")
stack_index :: proc(s: [dynamic]^Html_Node, n: ^Html_Node) -> int {
	#reverse for x, i in s do if x == n do return i
	return -1
}

@(private = "file")
stack_remove :: proc(s: ^[dynamic]^Html_Node, n: ^Html_Node) {
	if i := stack_index(s^, n); i >= 0 do ordered_remove(s, i)
}

@(private = "file")
replace_nul :: proc(s: string) -> string {
	out, _ := strings.replace_all(s, "\x00", "\uFFFD")
	return out
}

@(private = "file")
SCOPE_STOPS_HTML := [?]string {
	"applet",
	"caption",
	"html",
	"table",
	"td",
	"th",
	"marquee",
	"object",
	"template",
	"select",
}
@(private = "file")
SCOPE_STOPS_MATH := [?]string{"annotation-xml", "mi", "mn", "mo", "ms", "mtext"}
@(private = "file")
SCOPE_STOPS_SVG := [?]string{"desc", "foreignObject", "title"}

@(private = "file")
index_in_scope :: proc(p: ^Parser, s: Scope, tags: ..string) -> int {
	#reverse for n, i in p.oe {
		tag := n.data
		if n.namespace == "" {
			for t in tags do if t == tag do return i

			switch s {
			case .Default:
			case .List_Item:
				if tag == "ol" || tag == "ul" do return -1
			case .Button:
				if tag == "button" do return -1
			case .Table:
				if tag == "html" || tag == "table" || tag == "template" do return -1
			}
		}

		if s != .Table {
			stops: []string
			switch n.namespace {
			case "":
				stops = SCOPE_STOPS_HTML[:]
			case "math":
				stops = SCOPE_STOPS_MATH[:]
			case "svg":
				stops = SCOPE_STOPS_SVG[:]
			}
			for t in stops do if t == tag do return -1
		}
	}
	return -1
}

@(private = "file")
in_scope :: proc(p: ^Parser, s: Scope, tags: ..string) -> bool {return index_in_scope(p, s, ..tags) != -1}

@(private = "file")
pop_until :: proc(p: ^Parser, s: Scope, tags: ..string) -> bool {
	i := index_in_scope(p, s, ..tags)
	if i == -1 do return false
	resize(&p.oe, i)
	return true
}

@(private = "file")
pop :: proc(p: ^Parser) -> ^Html_Node {
	if len(p.oe) == 0 do return nil
	return pop_safe(&p.oe) or_else nil
}

@(private = "file")
generate_implied_end_tags :: proc(p: ^Parser, exceptions: ..string) {
	i := len(p.oe) - 1
	loop: for ; i >= 0; i -= 1 {
		n := p.oe[i]
		if n.type != .Element do break
		if slice.contains([]string{"dd", "dt", "li", "optgroup", "option", "p", "rb", "rp", "rt", "rtc"}, n.data) {
			for e in exceptions do if n.data == e do break loop
			continue
		}
		break
	}
	resize(&p.oe, i + 1)
}

@(private = "file")
add_child :: proc(p: ^Parser, n: ^Html_Node) {
	html_append_child(top(p), n)
	if n.type == .Element do append(&p.oe, n)
}

@(private = "file")
add_text :: proc(p: ^Parser, text: string) {
	if text == "" do return
	t := top(p)
	if last := t.last_child; last != nil && last.type == .Text {
		last.data = strings.concatenate({last.data, text})
		return
	}

	n := new(Html_Node)
	n.type, n.data = .Text, text
	add_child(p, n)
}

@(private = "file")
add_element :: proc(p: ^Parser) {
	n := new(Html_Node)
	n.type, n.data, n.attrs = .Element, p.tok.data, p.tok.attrs
	add_child(p, n)
}

@(private = "file")
attr_less :: proc(a, b: Html_Attr) -> bool {
	if a.namespace != b.namespace do return a.namespace < b.namespace
	if a.key != b.key do return a.key < b.key
	return a.val < b.val
}

@(private = "file")
add_formatting_element :: proc(p: ^Parser) {
	tag := p.tok.data
	add_element(p)
	t := top(p)
	slice.sort_by(t.attrs[:], attr_less)

	// The Noah's Ark clause, with three per family instead of two.
	identical := 0
	#reverse for n in p.afe {
		if n.type == .Marker do break
		if n.type != .Element || n.namespace != "" || n.data != tag do continue
		if !slice.equal(n.attrs[:], t.attrs[:]) do continue
		identical += 1
		if identical >= 3 do stack_remove(&p.afe, n)
	}

	append(&p.afe, t)
}

@(private = "file")
clear_active_formatting :: proc(p: ^Parser) {
	for len(p.afe) > 0 {
		n := pop_safe(&p.afe) or_else nil
		if len(p.afe) == 0 || n.type == .Marker do return
	}
}

@(private = "file")
reconstruct_active_formatting :: proc(p: ^Parser) {
	if len(p.afe) == 0 do return
	n := p.afe[len(p.afe) - 1]
	if n.type == .Marker || stack_index(p.oe, n) != -1 do return

	i := len(p.afe) - 1
	for n.type != .Marker && stack_index(p.oe, n) == -1 {
		if i == 0 {
			i = -1
			break
		}
		i -= 1
		n = p.afe[i]
	}

	for {
		i += 1
		clone := html_clone(p.afe[i])
		add_child(p, clone)
		p.afe[i] = clone
		if i == len(p.afe) - 1 do break
	}
}

@(private = "file")
SPECIAL := [?]string {
	"address",
	"applet",
	"area",
	"article",
	"aside",
	"base",
	"basefont",
	"bgsound",
	"blockquote",
	"body",
	"br",
	"button",
	"caption",
	"center",
	"col",
	"colgroup",
	"dd",
	"details",
	"dir",
	"div",
	"dl",
	"dt",
	"embed",
	"fieldset",
	"figcaption",
	"figure",
	"footer",
	"form",
	"frame",
	"frameset",
	"h1",
	"h2",
	"h3",
	"h4",
	"h5",
	"h6",
	"head",
	"header",
	"hgroup",
	"hr",
	"html",
	"iframe",
	"img",
	"input",
	"keygen",
	"li",
	"link",
	"listing",
	"main",
	"marquee",
	"menu",
	"meta",
	"nav",
	"noembed",
	"noframes",
	"noscript",
	"object",
	"ol",
	"p",
	"param",
	"plaintext",
	"pre",
	"script",
	"section",
	"select",
	"source",
	"style",
	"summary",
	"table",
	"tbody",
	"td",
	"template",
	"textarea",
	"tfoot",
	"th",
	"thead",
	"title",
	"tr",
	"track",
	"ul",
	"wbr",
	"xmp",
}

@(private = "file")
is_special :: proc(n: ^Html_Node) -> bool {
	switch n.namespace {
	case "", "html":
		for s in SPECIAL do if s == n.data do return true
	case "math":
		return slice.contains([]string{"mi", "mo", "mn", "ms", "mtext", "annotation-xml"}, n.data)
	case "svg":
		return slice.contains([]string{"foreignObject", "desc", "title"}, n.data)
	}
	return false
}

html_integration_point :: proc(n: ^Html_Node) -> bool {
	if n.type != .Element do return false
	switch n.namespace {
	case "math":
		if n.data == "annotation-xml" {
			for a in n.attrs {
				if a.key == "encoding" && (strings.equal_fold(a.val, "text/html") || strings.equal_fold(a.val, "application/xhtml+xml")) do return true
			}
		}
	case "svg":
		return slice.contains([]string{"desc", "foreignObject", "title"}, n.data)
	}
	return false
}

@(private = "file")
mathml_text_integration_point :: proc(n: ^Html_Node) -> bool {
	return n.namespace == "math" && slice.contains([]string{"mi", "mo", "mn", "ms", "mtext"}, n.data)
}

@(private = "file")
BREAKOUT := [?]string {
	"b",
	"big",
	"blockquote",
	"body",
	"br",
	"center",
	"code",
	"dd",
	"div",
	"dl",
	"dt",
	"em",
	"embed",
	"h1",
	"h2",
	"h3",
	"h4",
	"h5",
	"h6",
	"head",
	"hr",
	"i",
	"img",
	"li",
	"listing",
	"menu",
	"meta",
	"nobr",
	"ol",
	"p",
	"pre",
	"ruby",
	"s",
	"small",
	"span",
	"strong",
	"strike",
	"sub",
	"sup",
	"table",
	"tt",
	"u",
	"ul",
	"var",
}

@(private = "file")
SVG_TAG_NAMES := map[string]string {
	"altglyph"            = "altGlyph",
	"altglyphdef"         = "altGlyphDef",
	"altglyphitem"        = "altGlyphItem",
	"animatecolor"        = "animateColor",
	"animatemotion"       = "animateMotion",
	"animatetransform"    = "animateTransform",
	"clippath"            = "clipPath",
	"feblend"             = "feBlend",
	"fecolormatrix"       = "feColorMatrix",
	"fecomponenttransfer" = "feComponentTransfer",
	"fecomposite"         = "feComposite",
	"feconvolvematrix"    = "feConvolveMatrix",
	"fediffuselighting"   = "feDiffuseLighting",
	"fedisplacementmap"   = "feDisplacementMap",
	"fedistantlight"      = "feDistantLight",
	"feflood"             = "feFlood",
	"fefunca"             = "feFuncA",
	"fefuncb"             = "feFuncB",
	"fefuncg"             = "feFuncG",
	"fefuncr"             = "feFuncR",
	"fegaussianblur"      = "feGaussianBlur",
	"feimage"             = "feImage",
	"femerge"             = "feMerge",
	"femergenode"         = "feMergeNode",
	"femorphology"        = "feMorphology",
	"feoffset"            = "feOffset",
	"fepointlight"        = "fePointLight",
	"fespecularlighting"  = "feSpecularLighting",
	"fespotlight"         = "feSpotLight",
	"fetile"              = "feTile",
	"feturbulence"        = "feTurbulence",
	"foreignobject"       = "foreignObject",
	"glyphref"            = "glyphRef",
	"lineargradient"      = "linearGradient",
	"radialgradient"      = "radialGradient",
	"textpath"            = "textPath",
}

@(private = "file")
SVG_ATTR_NAMES := map[string]string {
	"attributename"       = "attributeName",
	"attributetype"       = "attributeType",
	"basefrequency"       = "baseFrequency",
	"baseprofile"         = "baseProfile",
	"calcmode"            = "calcMode",
	"clippathunits"       = "clipPathUnits",
	"diffuseconstant"     = "diffuseConstant",
	"edgemode"            = "edgeMode",
	"filterunits"         = "filterUnits",
	"glyphref"            = "glyphRef",
	"gradienttransform"   = "gradientTransform",
	"gradientunits"       = "gradientUnits",
	"kernelmatrix"        = "kernelMatrix",
	"kernelunitlength"    = "kernelUnitLength",
	"keypoints"           = "keyPoints",
	"keysplines"          = "keySplines",
	"keytimes"            = "keyTimes",
	"lengthadjust"        = "lengthAdjust",
	"limitingconeangle"   = "limitingConeAngle",
	"markerheight"        = "markerHeight",
	"markerunits"         = "markerUnits",
	"markerwidth"         = "markerWidth",
	"maskcontentunits"    = "maskContentUnits",
	"maskunits"           = "maskUnits",
	"numoctaves"          = "numOctaves",
	"pathlength"          = "pathLength",
	"patterncontentunits" = "patternContentUnits",
	"patterntransform"    = "patternTransform",
	"patternunits"        = "patternUnits",
	"pointsatx"           = "pointsAtX",
	"pointsaty"           = "pointsAtY",
	"pointsatz"           = "pointsAtZ",
	"preservealpha"       = "preserveAlpha",
	"preserveaspectratio" = "preserveAspectRatio",
	"primitiveunits"      = "primitiveUnits",
	"refx"                = "refX",
	"refy"                = "refY",
	"repeatcount"         = "repeatCount",
	"repeatdur"           = "repeatDur",
	"requiredextensions"  = "requiredExtensions",
	"requiredfeatures"    = "requiredFeatures",
	"specularconstant"    = "specularConstant",
	"specularexponent"    = "specularExponent",
	"spreadmethod"        = "spreadMethod",
	"startoffset"         = "startOffset",
	"stddeviation"        = "stdDeviation",
	"stitchtiles"         = "stitchTiles",
	"surfacescale"        = "surfaceScale",
	"systemlanguage"      = "systemLanguage",
	"tablevalues"         = "tableValues",
	"targetx"             = "targetX",
	"targety"             = "targetY",
	"textlength"          = "textLength",
	"viewbox"             = "viewBox",
	"viewtarget"          = "viewTarget",
	"xchannelselector"    = "xChannelSelector",
	"ychannelselector"    = "yChannelSelector",
	"zoomandpan"          = "zoomAndPan",
}

@(private = "file")
adjust_attribute_names :: proc(attrs: []Html_Attr, math: bool) {
	for &a in attrs {
		if math {
			if a.key == "definitionurl" do a.key = "definitionURL"
		} else if name, ok := SVG_ATTR_NAMES[a.key]; ok {
			a.key = name
		}
	}
}

@(private = "file")
adjust_foreign_attributes :: proc(attrs: []Html_Attr) {
	for &a in attrs {
		if a.key == "" || a.key[0] != 'x' do continue
		if slice.contains(
			[]string {
				"xlink:actuate",
				"xlink:arcrole",
				"xlink:href",
				"xlink:role",
				"xlink:show",
				"xlink:title",
				"xlink:type",
				"xml:lang",
				"xml:space",
				"xmlns:xlink",
			},
			a.key,
		) {
			j := strings.index_byte(a.key, ':')
			a.namespace, a.key = a.key[:j], a.key[j + 1:]
		}
	}
}

// in_foreign_content: the fragment's context is <body>, so the bottom of the stack is HTML.
@(private = "file")
in_foreign_content :: proc(p: ^Parser) -> bool {
	if len(p.oe) <= 1 do return false
	n := top(p)
	if n.namespace == "" do return false

	if mathml_text_integration_point(n) {
		if p.tok.type == .Start_Tag && p.tok.data != "mglyph" && p.tok.data != "malignmark" do return false
		if p.tok.type == .Text do return false
	}

	if n.namespace == "math" && n.data == "annotation-xml" && p.tok.type == .Start_Tag && p.tok.data == "svg" do return false
	if html_integration_point(n) && (p.tok.type == .Start_Tag || p.tok.type == .Text) do return false

	return p.tok.type != .Error
}

@(private = "file")
parse_foreign_content :: proc(p: ^Parser) -> bool {
	#partial switch p.tok.type {
	case .Text:
		add_text(p, replace_nul(p.tok.data))
	case .Comment:
		n := new(Html_Node)
		n.type, n.data = .Comment, p.tok.data
		add_child(p, n)

	case .Start_Tag:
		b := false
		for x in BREAKOUT do if x == p.tok.data do b = true

		if p.tok.data == "font" {
			for a in p.tok.attrs do if slice.contains([]string{"color", "face", "size"}, a.key) {
				b = true
				break
			}
		}

		if b {
			#reverse for n, i in p.oe {
				if n.namespace == "" || html_integration_point(n) || mathml_text_integration_point(n) {
					resize(&p.oe, i + 1)
					break
				}
			}
			return in_body(p)
		}

		current := top(p)
		switch current.namespace {
		case "math":
			adjust_attribute_names(p.tok.attrs[:], true)
		case "svg":
			if x, ok := SVG_TAG_NAMES[p.tok.data]; ok do p.tok.data = x
			adjust_attribute_names(p.tok.attrs[:], false)
		}
		adjust_foreign_attributes(p.tok.attrs[:])
		namespace := current.namespace
		add_element(p)
		top(p).namespace = namespace

		// Don't let the tokenizer go into raw text mode in foreign content (e.g. an SVG <title>).
		p.z.raw_tag = ""
		if p.self_closing {
			pop(p)
			p.self_closing = false
		}

	case .End_Tag:
		if strings.equal_fold(top(p).data, p.tok.data) {
			pop(p)
			return true
		}

		#reverse for n, i in p.oe {
			if strings.equal_fold(n.data, p.tok.data) {
				resize(&p.oe, i)
				return true
			}
			if i > 0 && p.oe[i - 1].namespace == "" do break
		}
		return in_body(p)
	}
	return true
}

@(private = "file")
parse_raw_text_element :: proc(p: ^Parser) {
	add_element(p)
	p.mode = .Text
}

@(private = "file")
text_mode :: proc(p: ^Parser) -> bool {
	#partial switch p.tok.type {
	case .Error:
		pop(p)
	case .Text:
		d := p.tok.data
		if n := top(p); n.data == "textarea" && n.first_child == nil {
			d = strings.trim_prefix(d, "\r")
			d = strings.trim_prefix(d, "\n")
		}
		if d != "" do add_text(p, d)
		return true

	case .End_Tag:
		pop(p)
	}

	p.mode = .In_Body
	return p.tok.type == .End_Tag
}

@(private = "file")
parse_implied :: proc(p: ^Parser, type: Tok_Type, data: string) {
	saved, saved_self := p.tok, p.self_closing
	p.tok = Token {
		type = type,
		data = data,
	}
	p.self_closing = false
	parse_current(p)
	p.tok, p.self_closing = saved, saved_self
}

@(private = "file")
in_body :: proc(p: ^Parser) -> bool {
	tag := p.tok.data
	#partial switch p.tok.type {
	case .Text:
		d := p.tok.data
		if n := top(p); (n.data == "pre" || n.data == "listing") && n.namespace == "" && n.first_child == nil {
			// Ignore a newline at the start of a <pre> block.
			d = strings.trim_prefix(d, "\r")
			d = strings.trim_prefix(d, "\n")
		}

		d, _ = strings.remove_all(d, "\x00")
		if d == "" do return true
		reconstruct_active_formatting(p)
		add_text(p, d)

	case .Start_Tag:
		switch tag {
		case "html",
		     "body",
		     "frameset",
		     "caption",
		     "col",
		     "colgroup",
		     "frame",
		     "head",
		     "tbody",
		     "td",
		     "tfoot",
		     "th",
		     "thead",
		     "tr":
			if !slice.contains([]string{"html", "body", "frameset", "head", "frame"}, tag) &&
			   in_scope(p, .Table, "table") {
				table_start_tag(p)
			}

		case "base", "basefont", "bgsound", "link", "meta":
			add_element(p)
			pop(p)
			p.self_closing = false

		case "noframes", "script", "style", "title":
			parse_raw_text_element(p)
		case "template":
			add_element(p)
			append(&p.afe, &scope_marker)
		case "address",
		     "article",
		     "aside",
		     "blockquote",
		     "center",
		     "details",
		     "dialog",
		     "dir",
		     "div",
		     "dl",
		     "fieldset",
		     "figcaption",
		     "figure",
		     "footer",
		     "header",
		     "hgroup",
		     "main",
		     "menu",
		     "nav",
		     "ol",
		     "p",
		     "search",
		     "section",
		     "summary",
		     "ul":
			pop_until(p, .Button, "p")
			add_element(p)
		case "h1", "h2", "h3", "h4", "h5", "h6":
			pop_until(p, .Button, "p")
			if n := top(p); slice.contains([]string{"h1", "h2", "h3", "h4", "h5", "h6"}, n.data) && n.namespace == "" do pop(p)
			add_element(p)

		case "pre", "listing", "plaintext":
			pop_until(p, .Button, "p")
			add_element(p)
		case "form":
			if p.form != nil do return true
			pop_until(p, .Button, "p")
			add_element(p)
			p.form = top(p)

		case "li", "dd", "dt":
			#reverse for n, i in p.oe {
				if tag == "li" ? n.data == "li" : (n.data == "dd" || n.data == "dt") {
					resize(&p.oe, i)
				} else if slice.contains([]string{"address", "div", "p"}, n.data) || !is_special(n) {
					continue
				}
				break
			}

			pop_until(p, .Button, "p")
			add_element(p)

		case "button":
			if in_scope(p, .Default, "button") {
				generate_implied_end_tags(p)
				pop_until(p, .Default, "button")
			}

			reconstruct_active_formatting(p)
			add_element(p)

		case "a":
			#reverse for n in p.afe {
				if n.type == .Marker do break
				if n.type == .Element && n.data == "a" {
					end_tag_formatting(p, "a")
					stack_remove(&p.oe, n)
					stack_remove(&p.afe, n)
					break
				}
			}

			reconstruct_active_formatting(p)
			add_formatting_element(p)

		case "b", "big", "code", "em", "font", "i", "s", "small", "strike", "strong", "tt", "u":
			reconstruct_active_formatting(p)
			add_formatting_element(p)
		case "nobr":
			reconstruct_active_formatting(p)
			if in_scope(p, .Default, "nobr") {
				end_tag_formatting(p, "nobr")
				reconstruct_active_formatting(p)
			}
			add_formatting_element(p)

		case "applet", "marquee", "object":
			reconstruct_active_formatting(p)
			add_element(p)
			append(&p.afe, &scope_marker)

		case "table":
			pop_until(p, .Button, "p")
			add_element(p)
		case "area", "br", "embed", "img", "keygen", "wbr", "input":
			if tag == "input" do pop_until(p, .Default, "select")
			reconstruct_active_formatting(p)
			add_element(p)
			pop(p)
			p.self_closing = false

		case "param", "source", "track":
			add_element(p)
			pop(p)
			p.self_closing = false

		case "hr":
			if in_scope(p, .Button, "p") {
				generate_implied_end_tags(p, "p")
				pop_until(p, .Default, "p")
			}
			if in_scope(p, .Default, "select") do generate_implied_end_tags(p)
			add_element(p)
			pop(p)
			p.self_closing = false

		case "image":
			p.tok.data = "img"
			return false
		case "textarea":
			add_element(p)
			p.mode = .Text
		case "xmp":
			pop_until(p, .Button, "p")
			reconstruct_active_formatting(p)
			parse_raw_text_element(p)

		case "iframe", "noembed", "noscript":
			parse_raw_text_element(p)
		case "select":
			if pop_until(p, .Default, "select") do return true
			reconstruct_active_formatting(p)
			add_element(p)

		case "option", "optgroup":
			if in_scope(p, .Default, "select") {
				if tag == "option" do generate_implied_end_tags(p, "optgroup")
				else do generate_implied_end_tags(p)
			} else if top(p).data == "option" {
				pop(p)
			}

			reconstruct_active_formatting(p)
			add_element(p)

		case "rb", "rtc":
			if in_scope(p, .Default, "ruby") do generate_implied_end_tags(p)
			add_element(p)
		case "rp", "rt":
			if in_scope(p, .Default, "ruby") do generate_implied_end_tags(p, "rtc")
			add_element(p)
		case "math", "svg":
			reconstruct_active_formatting(p)
			adjust_attribute_names(p.tok.attrs[:], tag == "math")
			adjust_foreign_attributes(p.tok.attrs[:])
			add_element(p)
			top(p).namespace = tag
			if p.self_closing {
				pop(p)
				p.self_closing = false
			}

		case:
			reconstruct_active_formatting(p)
			add_element(p)
		}

	case .End_Tag:
		switch tag {
		case "body", "html":
		case "address",
		     "article",
		     "aside",
		     "blockquote",
		     "button",
		     "center",
		     "details",
		     "dialog",
		     "dir",
		     "div",
		     "dl",
		     "fieldset",
		     "figcaption",
		     "figure",
		     "footer",
		     "header",
		     "hgroup",
		     "listing",
		     "main",
		     "menu",
		     "nav",
		     "ol",
		     "pre",
		     "search",
		     "section",
		     "select",
		     "summary",
		     "ul":
			if !in_scope(p, .Default, tag) do return true
			generate_implied_end_tags(p)
			pop_until(p, .Default, tag)

		case "form":
			node := p.form
			p.form = nil
			i := index_in_scope(p, .Default, "form")
			if node == nil || i == -1 || p.oe[i] != node do return true
			generate_implied_end_tags(p)
			stack_remove(&p.oe, node)

		case "p":
			if !in_scope(p, .Button, "p") do parse_implied(p, .Start_Tag, "p")
			pop_until(p, .Button, "p")
		case "li":
			pop_until(p, .List_Item, "li")
		case "dd", "dt":
			pop_until(p, .Default, tag)
		case "h1", "h2", "h3", "h4", "h5", "h6":
			pop_until(p, .Default, "h1", "h2", "h3", "h4", "h5", "h6")
		case "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt", "u":
			end_tag_formatting(p, tag)
		case "applet", "marquee", "object", "template":
			if pop_until(p, .Default, tag) do clear_active_formatting(p)
		case "br":
			p.tok.type = .Start_Tag
			return false
		case "table", "caption", "tbody", "tfoot", "thead", "tr":
			pop_until(p, .Table, tag)
		case "td", "th":
			if pop_until(p, .Table, tag) do clear_active_formatting(p)
		case:
			end_tag_other(p, tag)
		}

	case .Comment:
		n := new(Html_Node)
		n.type, n.data = .Comment, p.tok.data
		add_child(p, n)
	}
	return true
}

// table_start_tag adds a table part inside an open table, with the implied parts around it.
@(private = "file")
table_start_tag :: proc(p: ^Parser) {
	tag := p.tok.data
	implied :: proc(p: ^Parser, data: string) {
		n := new(Html_Node)
		n.type, n.data = .Element, data
		add_child(p, n)
	}
	clear_to :: proc(p: ^Parser, tags: ..string) {
		for len(p.oe) > 1 && !slice.contains(tags, top(p).data) do pop(p)
	}
	switch tag {
	case "caption", "colgroup", "col", "tbody", "tfoot", "thead":
		clear_to(p, "table")
		add_element(p)
		if tag == "col" do pop(p)
		if tag == "caption" do append(&p.afe, &scope_marker)

	case "tr":
		if pop_until(p, .Table, "td", "th") do clear_active_formatting(p)
		clear_to(p, "tbody", "tfoot", "thead", "table")
		if top(p).data == "table" do implied(p, "tbody")
		add_element(p)

	case "td", "th":
		if pop_until(p, .Table, "td", "th") do clear_active_formatting(p)
		clear_to(p, "tr", "tbody", "tfoot", "thead", "table")
		if top(p).data == "table" do implied(p, "tbody")
		if top(p).data != "tr" do implied(p, "tr")
		add_element(p)
		append(&p.afe, &scope_marker)
	}
}

@(private = "file")
end_tag_other :: proc(p: ^Parser, tag: string) {
	#reverse for n, i in p.oe {
		if n.namespace == "" && n.data == tag {
			resize(&p.oe, i)
			break
		}
		if is_special(n) do break
	}
}

// end_tag_formatting is the adoption agency algorithm.
@(private = "file")
end_tag_formatting :: proc(p: ^Parser, tag: string) {
	if current := top(p); current.data == tag && stack_index(p.afe, current) == -1 {
		pop(p)
		return
	}

	for _ in 0 ..< 8 {
		formatting: ^Html_Node
		#reverse for n in p.afe {
			if n.type == .Marker do break
			if n.data == tag {
				formatting = n
				break
			}
		}

		if formatting == nil {
			end_tag_other(p, tag)
			return
		}

		fe_index := stack_index(p.oe, formatting)
		if fe_index == -1 {
			stack_remove(&p.afe, formatting)
			return
		}
		if !in_scope(p, .Default, tag) do return

		furthest: ^Html_Node
		for e in p.oe[fe_index:] {
			if is_special(e) {
				furthest = e
				break
			}
		}

		if furthest == nil {
			e := pop(p)
			for e != formatting do e = pop(p)
			stack_remove(&p.afe, e)
			return
		}

		common := p.oe[fe_index - 1]
		bookmark := stack_index(p.afe, formatting)
		last := furthest
		node := furthest
		x := stack_index(p.oe, node)
		j := 0
		for {
			j += 1
			x -= 1
			node = p.oe[x]
			if node == formatting do break

			if ni := stack_index(p.afe, node); j > 3 && ni > -1 {
				stack_remove(&p.afe, node)
				if ni <= bookmark do bookmark -= 1
				continue
			}

			if stack_index(p.afe, node) == -1 {
				stack_remove(&p.oe, node)
				continue
			}

			clone := html_clone(node)
			p.afe[stack_index(p.afe, node)] = clone
			p.oe[stack_index(p.oe, node)] = clone
			node = clone
			if last == furthest do bookmark = stack_index(p.afe, node) + 1
			if last.parent != nil do html_remove_child(last.parent, last)
			html_append_child(node, last)
			last = node
		}

		if last.parent != nil do html_remove_child(last.parent, last)
		html_append_child(common, last)

		clone := html_clone(formatting)
		for c := furthest.first_child; c != nil; {
			following := c.next_sibling
			html_remove_child(furthest, c)
			html_append_child(clone, c)
			c = following
		}
		html_append_child(furthest, clone)

		if old := stack_index(p.afe, formatting); old != -1 && old < bookmark do bookmark -= 1
		stack_remove(&p.afe, formatting)
		inject_at(&p.afe, bookmark, clone)

		stack_remove(&p.oe, formatting)
		inject_at(&p.oe, stack_index(p.oe, furthest) + 1, clone)
	}
}

@(private = "file")
parse_current :: proc(p: ^Parser) {
	if p.tok.type == .Self_Closing {
		p.self_closing = true
		p.tok.type = .Start_Tag
	}

	consumed := false
	for !consumed {
		if in_foreign_content(p) do consumed = parse_foreign_content(p)
		else if p.mode == .Text do consumed = text_mode(p)
		else do consumed = in_body(p)
	}

	p.self_closing = false
}

// html_parse_fragment parses src as the content of a <body>, returning its top-level nodes.
html_parse_fragment :: proc(src: string) -> (nodes: [dynamic]^Html_Node, problem: string) {
	p := Parser {
		z = {buf = src},
		doc = new(Html_Node),
	}

	root := new(Html_Node)
	root.type, root.data = .Element, "html"
	html_append_child(p.doc, root)
	append(&p.oe, root)

	c: Html_Check
	c.src = src
	for {
		top_node := top(&p)
		p.z.allow_cdata = top_node != nil && top_node.namespace != ""
		next(&p.z)
		p.tok = token(&p.z)
		check_token(&c, p.tok, p.z.raw.start, p.z.raw.end, p.z.dup_attr)
		parse_current(&p)
		if p.tok.type == .Error do break
		if len(p.oe) > 4 * MAX_DEPTH {
			return nil, err_limit("elements nest more than %d levels deep; flatten the structure", MAX_DEPTH)
		}
	}

	for c := root.first_child; c != nil; {
		following := c.next_sibling
		html_remove_child(root, c)
		append(&nodes, c)
		c = following
	}

	problem = check_end(&c, nodes[:])
	return
}

@(private = "file")
Html_Check :: struct {
	src:     string,
	open:    [dynamic]int,
	written: [dynamic]Written_Element,
	problem: string,
}

@(private = "file")
Written_Element :: struct {
	tag, parent: string,
	depth:       int,
	src:         Src,
}

@(private = "file")
check_token :: proc(c: ^Html_Check, tok: Token, at, end: int, dup_attr: string) {
	if c.problem != "" do return

	in_foreign := false
	for o in c.open do if c.written[o].tag == "svg" || c.written[o].tag == "math" do in_foreign = true

	#partial switch tok.type {
	case .Start_Tag, .Self_Closing:
		if dup_attr != "" {
			c.problem = fmt.aprintf("%s: <%s> sets %s twice; keep one", html_where(c.src, at), tok.data, dup_attr)
			return
		}
		parent := "the frame"
		if len(c.open) > 0 do parent = fmt.aprintf("<%s>", c.written[c.open[len(c.open) - 1]].tag)
		append(&c.written, Written_Element{tok.data, parent, len(c.open), {at, end, end, end}})

		if html_is_void(tok.data) do return
		if tok.type == .Self_Closing && !in_foreign && tok.data != "svg" && tok.data != "math" {
			c.problem = fmt.aprintf(
				"%s: <%s/> does not close itself in HTML; write <%s></%s>",
				html_where(c.src, at),
				tok.data,
				tok.data,
				tok.data,
			)
			return
		}
		if tok.type == .Self_Closing do return
		append(&c.open, len(c.written) - 1)

	case .End_Tag:
		if html_is_void(tok.data) {
			c.problem = fmt.aprintf(
				"%s: </%s> closes nothing: <%s> has no end tag",
				html_where(c.src, at),
				tok.data,
				tok.data,
			)
			return
		}
		if len(c.open) == 0 {
			c.problem = fmt.aprintf(
				"%s: </%s> closes nothing: no <%s> is open",
				html_where(c.src, at),
				tok.data,
				tok.data,
			)
			return
		}
		last := &c.written[c.open[len(c.open) - 1]]
		if strings.equal_fold(last.tag, tok.data) {
			last.src.close_start, last.src.end = at, end
			resize(&c.open, len(c.open) - 1)
			return
		}
		for o in c.open {
			if strings.equal_fold(c.written[o].tag, tok.data) {
				c.problem = fmt.aprintf(
					"%s: </%s> comes while <%s> (%s) is still open; close the <%s> first",
					html_where(c.src, at),
					tok.data,
					last.tag,
					html_where(c.src, last.src.start),
					last.tag,
				)
				return
			}
		}
		c.problem = fmt.aprintf("%s: </%s> closes nothing: no <%s> is open", html_where(c.src, at), tok.data, tok.data)
	}
}

@(private = "file")
check_end :: proc(c: ^Html_Check, nodes: []^Html_Node) -> string {
	if c.problem != "" do return c.problem
	if len(c.open) > 0 {
		o := c.written[c.open[len(c.open) - 1]]
		return fmt.aprintf("%s: <%s> is never closed; add </%s>", html_where(c.src, o.src.start), o.tag, o.tag)
	}

	Built :: struct {
		node:  ^Html_Node,
		depth: int,
	}
	built: [dynamic]Built
	walk :: proc(built: ^[dynamic]Built, n: ^Html_Node, depth: int) {
		if n.type != .Element do return
		append(built, Built{n, depth})
		for k := n.first_child; k != nil; k = k.next_sibling do walk(built, k, depth + 1)
	}
	for n in nodes do walk(&built, n, 0)

	for w, i in c.written {
		if i < len(built) && strings.equal_fold(built[i].node.data, w.tag) && built[i].depth == w.depth {
			built[i].node.src = w.src
			continue
		}
		return fmt.aprintf(
			"%s: <%s> can't go in %s here: an HTML parser would move or close elements around it, so the result would not be what is written. Restructure it, such as a <div> in place of a <p> or <a> that holds blocks",
			html_where(c.src, w.src.start),
			w.tag,
			w.parent,
		)
	}
	if len(built) > len(c.written) {
		return fmt.aprintf(
			"the HTML parser added <%s>, which is not written; write the full structure",
			built[len(c.written)].node.data,
		)
	}
	return ""
}


html_where :: proc(src: string, at: int) -> string {
	line, col := 1, 1
	for r, i in src {
		if i >= at do break
		if r == '\n' {
			line += 1
			col = 1
		} else {
			col += 1
		}
	}
	return fmt.aprintf("line %d, col %d", line, col)
}

// Rendering.

HTML_VOID := [?]string {
	"area",
	"base",
	"br",
	"col",
	"embed",
	"hr",
	"img",
	"input",
	"keygen",
	"link",
	"meta",
	"param",
	"source",
	"track",
	"wbr",
}

html_is_void :: proc(tag: string) -> bool {
	for v in HTML_VOID do if v == tag do return true
	return false
}

html_escape :: proc(b: ^strings.Builder, s: string) {
	for i in 0 ..< len(s) {
		switch s[i] {
		case '&':
			strings.write_string(b, "&amp;")
		case '\'':
			strings.write_string(b, "&#39;")
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case '"':
			strings.write_string(b, "&#34;")
		case '\r':
			strings.write_string(b, "&#13;")
		case:
			strings.write_byte(b, s[i])
		}
	}
}

@(private = "file")
escape_comment :: proc(b: ^strings.Builder, s: string) {
	for j in 0 ..< len(s) {
		switch s[j] {
		case '&':
			strings.write_string(b, "&amp;")
		case '>':
			if j > 0 && s[j - 1] != '!' && s[j - 1] != '-' {
				strings.write_byte(b, '>')
			} else {
				strings.write_string(b, "&gt;")
			}

		case:
			strings.write_byte(b, s[j])
		}
	}
}

@(private = "file")
child_text_literal :: proc(n: ^Html_Node) -> bool {
	if n.namespace != "" do return false
	if !slice.contains([]string{"iframe", "noembed", "noframes", "noscript", "plaintext", "script", "style", "xmp"}, n.data) do return false

	for a := n.parent; a != nil; a = a.parent {
		if a.namespace != "" {
			if !html_integration_point(a) do return false
			break
		}
	}

	return true
}

// html_render writes n as x/net/html's Render does.
html_render :: proc(b: ^strings.Builder, n: ^Html_Node) -> string {
	stop: bool
	return render1(b, n, &stop)
}

// render1 sets stop after a <plaintext>, which ends the output.
@(private = "file")
render1 :: proc(b: ^strings.Builder, n: ^Html_Node, stop: ^bool) -> string {
	switch n.type {
	case .Text:
		html_escape(b, n.data)
		return ""
	case .Comment:
		strings.write_string(b, "<!--")
		escape_comment(b, n.data)
		strings.write_string(b, "-->")
		return ""

	case .Doctype:
		strings.write_string(b, "<!DOCTYPE ")
		html_escape(b, n.data)
		strings.write_byte(b, '>')
		return ""

	case .Marker:
		return "html: unknown node type"
	case .Element:
	}

	strings.write_byte(b, '<')
	strings.write_string(b, n.data)

	for a in n.attrs {
		strings.write_byte(b, ' ')
		if a.namespace != "" {
			strings.write_string(b, a.namespace)
			strings.write_byte(b, ':')
		}
		strings.write_string(b, a.key)
		strings.write_string(b, `="`)
		html_escape(b, a.val)
		strings.write_byte(b, '"')
	}

	if html_is_void(n.data) {
		if n.first_child != nil do return fmt.aprintf("html: void element <%s> has child nodes", n.data)
		strings.write_string(b, "/>")
		return ""
	}

	strings.write_byte(b, '>')

	if c := n.first_child;
	   c != nil &&
	   c.type == .Text &&
	   strings.has_prefix(c.data, "\n") &&
	   slice.contains([]string{"pre", "listing", "textarea"}, n.data) {
		strings.write_byte(b, '\n')
	}

	literal := child_text_literal(n)

	for c := n.first_child; c != nil; c = c.next_sibling {
		if literal && c.type == .Text {
			strings.write_string(b, c.data)
		} else {
			if err := render1(b, c, stop); err != "" do return err
			if stop^ do return ""
		}
	}

	if literal && n.data == "plaintext" {
		stop^ = true
		return ""
	}

	strings.write_string(b, "</")
	strings.write_string(b, n.data)
	strings.write_byte(b, '>')
	return ""
}
