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
	namespace, key, value: string,
}

Html_Node :: struct {
	type:                                                        Html_Type,
	data, namespace:                                             string,
	attrs:                                                       [dynamic]Html_Attr,
	parent, first_child, last_child, prev_sibling, next_sibling: ^Html_Node,
	at:                                                          Source_Span,
	// svg_inner is what an <svg> holds, on a thread with a memo. When the memo already knows how
	// it draws, the element has no children.
	svg_inner:                                                   string,
}

html_append_child :: proc(parent, child: ^Html_Node) {
	last := parent.last_child
	if last != nil {
		last.next_sibling = child
	} else {
		parent.first_child = child
	}

	parent.last_child = child
	child.parent = parent
	child.prev_sibling = last
}

html_remove_child :: proc(parent, child: ^Html_Node) {
	if child.prev_sibling != nil {
		child.prev_sibling.next_sibling = child.next_sibling
	} else {
		parent.first_child = child.next_sibling
	}

	if child.next_sibling != nil {
		child.next_sibling.prev_sibling = child.prev_sibling
	} else {
		parent.last_child = child.prev_sibling
	}

	child.parent = nil
	child.prev_sibling = nil
	child.next_sibling = nil
}

html_clone :: proc(node: ^Html_Node) -> ^Html_Node {
	clone := new(Html_Node)
	clone.type = node.type
	clone.data = node.data
	clone.namespace = node.namespace
	for attr in node.attrs {
		append(&clone.attrs, attr)
	}

	return clone
}

html_attr :: proc(element: ^Html_Node, name: string) -> (string, bool) {
	for attr in element.attrs {
		if attr.namespace == "" && attr.key == name {
			return attr.value, true
		}
	}

	return "", false
}

// html_is_atom reports whether name is a tag or attribute name HTML knows.
html_is_atom :: proc(name: string) -> bool {
	_, found := slice.binary_search(HTML_ATOMS[:], name)
	return found
}

// Tokenizer.

@(private = "file")
Token_Type :: enum u8 {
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
	input:                                 string,
	err:                                   bool,
	raw, data:                             Span,
	token_type:                            Token_Type,
	pending:                               [2]Span,
	attr:                                  [dynamic][2]Span,
	attr_names:                            [dynamic]string,
	duplicate_attr:                        string,
	raw_tag:                               string,
	text_is_raw, convert_nul, allow_cdata: bool,
}

@(private = "file")
Token :: struct {
	type:  Token_Type,
	data:  string,
	attrs: [dynamic]Html_Attr,
}

@(private = "file")
read_byte :: proc(tokenizer: ^Tokenizer) -> byte {
	if tokenizer.raw.end >= len(tokenizer.input) {
		tokenizer.err = true
		return 0
	}

	next_byte := tokenizer.input[tokenizer.raw.end]
	tokenizer.raw.end += 1

	return next_byte
}

@(private = "file")
skip_white_space :: proc(tokenizer: ^Tokenizer) {
	if tokenizer.err do return

	for {
		char := read_byte(tokenizer)
		if tokenizer.err do return

		switch char {
		case ' ', '\n', '\r', '\t', '\f':
		case:
			tokenizer.raw.end -= 1
			return
		}
	}
}

@(private = "file")
read_raw_or_rcdata :: proc(tokenizer: ^Tokenizer) {
	loop: for {
		char := read_byte(tokenizer)
		if tokenizer.err do break
		if char != '<' do continue

		char = read_byte(tokenizer)
		if tokenizer.err do break

		if char != '/' {
			tokenizer.raw.end -= 1
			continue
		}

		if read_raw_end_tag(tokenizer) || tokenizer.err {
			break loop
		}
	}

	tokenizer.data.end = tokenizer.raw.end
	// A textarea's or title's RCDATA can contain escaped entities.
	tokenizer.text_is_raw = tokenizer.raw_tag != "textarea" && tokenizer.raw_tag != "title"
	tokenizer.raw_tag = ""
}

@(private = "file")
read_raw_end_tag :: proc(tokenizer: ^Tokenizer) -> bool {
	for i in 0 ..< len(tokenizer.raw_tag) {
		char := read_byte(tokenizer)
		if tokenizer.err do return false

		tag_byte := tokenizer.raw_tag[i]
		upper_tag_byte := tag_byte - ('a' - 'A')
		if char != tag_byte && char != upper_tag_byte {
			tokenizer.raw.end -= 1
			return false
		}
	}

	char := read_byte(tokenizer)
	if tokenizer.err do return false

	switch char {
	case ' ', '\n', '\r', '\t', '\f', '/', '>':
		tokenizer.raw.end -= len("</") + 1 + len(tokenizer.raw_tag)
		return true
	}

	tokenizer.raw.end -= 1
	return false
}

@(private = "file")
read_comment :: proc(tokenizer: ^Tokenizer) {
	tokenizer.data.start = tokenizer.raw.end
	defer if tokenizer.data.end < tokenizer.data.start {
		tokenizer.data.end = tokenizer.data.start
	}

	dash_count := 0
	beginning := true

	for {
		char := read_byte(tokenizer)
		if tokenizer.err {
			tokenizer.data.end = abrupt_comment_data_end(tokenizer)
			return
		}

		switch char {
		case '-':
			dash_count += 1
			continue

		case '>':
			if dash_count >= 2 || beginning {
				tokenizer.data.end = tokenizer.raw.end - len("-->")
				return
			}

		case '!':
			if dash_count >= 2 {
				char = read_byte(tokenizer)
				if tokenizer.err {
					tokenizer.data.end = abrupt_comment_data_end(tokenizer)
					return
				} else if char == '>' {
					tokenizer.data.end = tokenizer.raw.end - len("--!>")
					return
				} else if char == '-' {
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
abrupt_comment_data_end :: proc(tokenizer: ^Tokenizer) -> int {
	raw := tokenizer.input[tokenizer.raw.start:tokenizer.raw.end]
	if len(raw) >= len("<!--") {
		raw = raw[len("<!--"):]
		if strings.has_suffix(raw, "--!") {
			return tokenizer.raw.end - len("--!")
		}
		if strings.has_suffix(raw, "--") {
			return tokenizer.raw.end - len("--")
		}
		if strings.has_suffix(raw, "-") {
			return tokenizer.raw.end - len("-")
		}
	}

	return tokenizer.raw.end
}

@(private = "file")
read_until_close_angle :: proc(tokenizer: ^Tokenizer) {
	tokenizer.data.start = tokenizer.raw.end

	for {
		char := read_byte(tokenizer)
		if tokenizer.err {
			tokenizer.data.end = tokenizer.raw.end
			return
		}
		if char == '>' {
			tokenizer.data.end = tokenizer.raw.end - 1
			return
		}
	}
}

@(private = "file")
read_markup_declaration :: proc(tokenizer: ^Tokenizer) -> Token_Type {
	tokenizer.data.start = tokenizer.raw.end
	opening: [2]byte

	for i in 0 ..< 2 {
		opening[i] = read_byte(tokenizer)
		if tokenizer.err {
			tokenizer.data.end = tokenizer.raw.end
			if i == 1 && opening[0] == '>' {
				tokenizer.data.end -= 1
			}

			return .Comment
		}
	}

	if opening[0] == '-' && opening[1] == '-' {
		read_comment(tokenizer)
		return .Comment
	}

	tokenizer.raw.end -= 2
	if read_doctype(tokenizer) do return .Doctype

	if tokenizer.allow_cdata && read_cdata(tokenizer) {
		tokenizer.convert_nul = true
		return .Text
	}

	read_until_close_angle(tokenizer)
	return .Comment
}

@(private = "file")
read_doctype :: proc(tokenizer: ^Tokenizer) -> bool {
	expected := "DOCTYPE"

	for i in 0 ..< len(expected) {
		char := read_byte(tokenizer)
		if tokenizer.err {
			// At the end of input the declaration is read again as a comment.
			tokenizer.raw.end = tokenizer.data.start
			tokenizer.err = false
			return false
		}

		lower_expected := expected[i] + ('a' - 'A')
		if char != expected[i] && char != lower_expected {
			tokenizer.raw.end = tokenizer.data.start
			return false
		}
	}

	skip_white_space(tokenizer)
	if tokenizer.err {
		tokenizer.data.start = tokenizer.raw.end
		tokenizer.data.end = tokenizer.raw.end
		return true
	}

	read_until_close_angle(tokenizer)
	return true
}

@(private = "file")
read_cdata :: proc(tokenizer: ^Tokenizer) -> bool {
	expected := "[CDATA["

	for i in 0 ..< len(expected) {
		char := read_byte(tokenizer)
		if tokenizer.err {
			tokenizer.raw.end = tokenizer.data.start
			tokenizer.err = false
			return false
		}
		if char != expected[i] {
			tokenizer.raw.end = tokenizer.data.start
			return false
		}
	}

	tokenizer.data.start = tokenizer.raw.end
	brackets := 0

	for {
		char := read_byte(tokenizer)
		if tokenizer.err {
			tokenizer.data.end = tokenizer.raw.end
			return true
		}

		switch char {
		case ']':
			brackets += 1

		case '>':
			if brackets >= 2 {
				tokenizer.data.end = tokenizer.raw.end - len("]]>")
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
read_start_tag :: proc(tokenizer: ^Tokenizer) -> Token_Type {
	read_tag(tokenizer, true)
	if tokenizer.err do return .Error

	name := lower(tokenizer.input[tokenizer.data.start:tokenizer.data.end])
	for raw_tag in RAW_TAGS {
		if name == raw_tag do tokenizer.raw_tag = raw_tag
	}

	attr_count := len(tokenizer.attr)
	slash_at := tokenizer.raw.end - 2
	ends_with_slash := !tokenizer.err && tokenizer.input[slash_at] == '/'
	slash_is_in_last_value :=
		attr_count > 0 && slash_at == tokenizer.attr[attr_count - 1][1].end - 1
	if ends_with_slash && !slash_is_in_last_value do return .Self_Closing

	return .Start_Tag
}

@(private = "file")
read_tag :: proc(tokenizer: ^Tokenizer, save_attr: bool) {
	clear(&tokenizer.attr)
	clear(&tokenizer.attr_names)
	tokenizer.duplicate_attr = ""
	read_tag_name(tokenizer)
	skip_white_space(tokenizer)
	if tokenizer.err do return

	for {
		char := read_byte(tokenizer)
		if tokenizer.err || char == '>' {
			break
		}

		tokenizer.raw.end -= 1
		read_tag_attr_key(tokenizer)
		read_tag_attr_val(tokenizer)

		key_span := tokenizer.pending[0]
		key := lower(tokenizer.input[key_span.start:key_span.end])
		if save_attr && key_span.start != key_span.end {
			if slice.contains(tokenizer.attr_names[:], key) {
				if tokenizer.duplicate_attr == "" {
					tokenizer.duplicate_attr = key
				}
			} else {
				append(&tokenizer.attr, tokenizer.pending)
				append(&tokenizer.attr_names, key)
			}
		}

		skip_white_space(tokenizer)
		if tokenizer.err do break
	}
}

@(private = "file")
read_tag_name :: proc(tokenizer: ^Tokenizer) {
	tokenizer.data.start = tokenizer.raw.end - 1
	for {
		char := read_byte(tokenizer)
		if tokenizer.err {
			tokenizer.data.end = tokenizer.raw.end
			return
		}

		switch char {
		case ' ', '\n', '\r', '\t', '\f':
			tokenizer.data.end = tokenizer.raw.end - 1
			return
		case '/', '>':
			tokenizer.raw.end -= 1
			tokenizer.data.end = tokenizer.raw.end
			return
		}
	}
}

@(private = "file")
read_tag_attr_key :: proc(tokenizer: ^Tokenizer) {
	tokenizer.pending[0].start = tokenizer.raw.end
	for {
		char := read_byte(tokenizer)
		if tokenizer.err {
			tokenizer.pending[0].end = tokenizer.raw.end
			return
		}

		switch char {
		case '=':
			if tokenizer.pending[0].start + 1 == tokenizer.raw.end {
				continue
			}

			fallthrough
		case ' ', '\n', '\r', '\t', '\f', '/', '>':
			tokenizer.raw.end -= 1
			tokenizer.pending[0].end = tokenizer.raw.end
			return
		}
	}
}

@(private = "file")
read_tag_attr_val :: proc(tokenizer: ^Tokenizer) {
	tokenizer.pending[1] = {tokenizer.raw.end, tokenizer.raw.end}
	skip_white_space(tokenizer)
	if tokenizer.err do return

	char := read_byte(tokenizer)
	if tokenizer.err do return
	if char == '/' do return

	if char != '=' {
		tokenizer.raw.end -= 1
		return
	}

	skip_white_space(tokenizer)
	if tokenizer.err do return

	quote := read_byte(tokenizer)
	if tokenizer.err do return

	switch quote {
	case '>':
		tokenizer.raw.end -= 1

	case '\'', '"':
		tokenizer.pending[1].start = tokenizer.raw.end
		length := strings.index_byte(tokenizer.input[tokenizer.raw.end:], quote)
		if length < 0 {
			tokenizer.raw.end = len(tokenizer.input)
			tokenizer.pending[1].end = tokenizer.raw.end
			tokenizer.err = true
			return
		}

		tokenizer.pending[1].end = tokenizer.raw.end + length
		tokenizer.raw.end += length + 1

	case:
		tokenizer.pending[1].start = tokenizer.raw.end - 1
		for {
			char = read_byte(tokenizer)
			if tokenizer.err {
				tokenizer.pending[1].end = tokenizer.raw.end
				return
			}

			switch char {
			case ' ', '\n', '\r', '\t', '\f':
				tokenizer.pending[1].end = tokenizer.raw.end - 1
				return
			case '>':
				tokenizer.raw.end -= 1
				tokenizer.pending[1].end = tokenizer.raw.end
				return
			}
		}
	}
}

@(private = "file")
next :: proc(tokenizer: ^Tokenizer) -> Token_Type {
	is_letter :: proc(char: byte) -> bool {
		return ('a' <= char && char <= 'z') || ('A' <= char && char <= 'Z')
	}

	tokenizer.raw.start = tokenizer.raw.end
	tokenizer.data = {tokenizer.raw.end, tokenizer.raw.end}

	if tokenizer.err {
		tokenizer.token_type = .Error
		return tokenizer.token_type
	}

	if tokenizer.raw_tag != "" {
		if tokenizer.raw_tag == "plaintext" {
			for !tokenizer.err {
				read_byte(tokenizer)
			}
			tokenizer.data.end = tokenizer.raw.end
			tokenizer.text_is_raw = true
		} else {
			read_raw_or_rcdata(tokenizer)
		}

		if tokenizer.data.end > tokenizer.data.start {
			tokenizer.token_type = .Text
			tokenizer.convert_nul = true
			return tokenizer.token_type
		}
	}

	tokenizer.text_is_raw = false
	tokenizer.convert_nul = false

	loop: for {
		char := read_byte(tokenizer)
		if tokenizer.err do break
		if char != '<' do continue

		char = read_byte(tokenizer)
		if tokenizer.err do break

		token_type: Token_Type
		switch {
		case is_letter(char):
			token_type = .Start_Tag
		case char == '/':
			token_type = .End_Tag
		case char == '!' || char == '?':
			token_type = .Comment
		case:
			tokenizer.raw.end -= 1
			continue
		}

		text_end := tokenizer.raw.end - 2
		if tokenizer.raw.start < text_end {
			tokenizer.raw.end = text_end
			tokenizer.data.end = text_end
			tokenizer.token_type = .Text
			return tokenizer.token_type
		}

		#partial switch token_type {
		case .Start_Tag:
			tokenizer.token_type = read_start_tag(tokenizer)
			return tokenizer.token_type

		case .End_Tag:
			char = read_byte(tokenizer)
			if tokenizer.err do break loop

			if char == '>' {
				tokenizer.token_type = .Comment
				return tokenizer.token_type
			}

			if is_letter(char) {
				read_tag(tokenizer, false)
				tokenizer.token_type = .End_Tag
				if tokenizer.err {
					tokenizer.token_type = .Error
				}

				return tokenizer.token_type
			}

			tokenizer.raw.end -= 1
			read_until_close_angle(tokenizer)
			tokenizer.token_type = .Comment
			return tokenizer.token_type

		case .Comment:
			if char == '!' {
				tokenizer.token_type = read_markup_declaration(tokenizer)
				return tokenizer.token_type
			}

			tokenizer.raw.end -= 1
			read_until_close_angle(tokenizer)
			tokenizer.token_type = .Comment
			return tokenizer.token_type
		}
	}

	if tokenizer.raw.start < tokenizer.raw.end {
		tokenizer.data.end = tokenizer.raw.end
		tokenizer.token_type = .Text
		return tokenizer.token_type
	}

	tokenizer.token_type = .Error
	return tokenizer.token_type
}

@(private = "file")
token :: proc(tokenizer: ^Tokenizer) -> Token {
	result := Token {
		type = tokenizer.token_type,
	}

	#partial switch tokenizer.token_type {
	case .Text, .Comment, .Doctype:
		text := convert_newlines(tokenizer.input[tokenizer.data.start:tokenizer.data.end])
		converts_nul := tokenizer.convert_nul || tokenizer.token_type == .Comment
		if converts_nul && strings.index_byte(text, 0) >= 0 {
			text = replace_nul(text)
		}
		if !tokenizer.text_is_raw {
			text = html_unescape(text, false)
		}
		result.data = text

	case .Start_Tag, .Self_Closing, .End_Tag:
		raw_name := tokenizer.input[tokenizer.data.start:tokenizer.data.end]
		result.data = lower(replace_nul(raw_name))
		if tokenizer.token_type != .End_Tag && len(tokenizer.attr) > 0 {
			result.attrs = make([dynamic]Html_Attr, 0, len(tokenizer.attr))
			for spans in tokenizer.attr {
				key_span := spans[0]
				value_span := spans[1]
				key := lower(replace_nul(tokenizer.input[key_span.start:key_span.end]))
				raw_value := replace_nul(tokenizer.input[value_span.start:value_span.end])
				value := html_unescape(convert_newlines(raw_value), true)
				append(&result.attrs, Html_Attr{key = key, value = value})
			}
		}
	}

	return result
}

@(private = "file")
convert_newlines :: proc(text: string) -> string {
	if strings.index_byte(text, '\r') < 0 do return text

	builder := strings.builder_make()
	for i := 0; i < len(text); i += 1 {
		if text[i] != '\r' {
			strings.write_byte(&builder, text[i])
			continue
		}

		if i + 1 < len(text) && text[i + 1] == '\n' {
			i += 1
		}
		strings.write_byte(&builder, '\n')
	}

	return strings.to_string(builder)
}

@(private = "file")
LONGEST_ENTITY_WITHOUT_SEMICOLON :: 6

@(private = "file")
lookup_entity :: proc(name: string) -> (Html_Entity, bool) {
	compare_name :: proc(entity: Html_Entity, name: string) -> slice.Ordering {
		return slice.Ordering(strings.compare(entity.name, name))
	}

	index, found := slice.binary_search_by(HTML_ENTITIES[:], name, compare_name)
	if !found do return {}, false

	return HTML_ENTITIES[index], true
}

@(private = "file")
unescape_entity :: proc(text: string, attribute: bool) -> (rune, rune, int) {
	cursor := 1
	if len(text) <= 1 do return '&', 0, 1

	if text[cursor] == '#' {
		if len(text) <= 2 do return '&', 0, 1

		cursor += 1
		char := text[cursor]
		hex := false

		if char == 'x' || char == 'X' {
			hex = true
			cursor += 1
		}

		digits_start := cursor
		code_point: rune
		loop: for cursor < len(text) {
			char = text[cursor]
			digit: rune
			switch {
			case '0' <= char && char <= '9':
				digit = rune(char) - '0'
			case hex && 'a' <= char && char <= 'f':
				digit = rune(char) - 'a' + 10
			case hex && 'A' <= char && char <= 'F':
				digit = rune(char) - 'A' + 10
			case:
				break loop
			}

			radix: rune = 10
			if hex {
				radix = 16
			}
			if code_point <= utf8.MAX_RUNE {
				code_point = radix * code_point + digit
			}
			cursor += 1
		}

		if cursor == digits_start do return '&', 0, 1

		if cursor < len(text) && text[cursor] == ';' {
			cursor += 1
		}

		is_surrogate := 0xD800 <= code_point && code_point <= 0xDFFF
		if 0x80 <= code_point && code_point <= 0x9F {
			code_point = HTML_REPLACEMENTS[code_point - 0x80]
		} else if code_point == 0 || is_surrogate || code_point > utf8.MAX_RUNE {
			code_point = utf8.RUNE_ERROR
		}

		return code_point, 0, cursor
	}

	for cursor < len(text) {
		char := text[cursor]
		cursor += 1

		is_letter := ('a' <= char && char <= 'z') || ('A' <= char && char <= 'Z')
		is_digit := '0' <= char && char <= '9'
		if is_letter || is_digit do continue

		if char != ';' {
			cursor -= 1
		}
		break
	}

	name := text[1:cursor]
	if name == "" do return '&', 0, 1

	ends_with_semicolon := name[len(name) - 1] == ';'
	followed_by_equals := len(text) > cursor && text[cursor] == '='
	if attribute && !ends_with_semicolon && followed_by_equals {
		return '&', 0, 1
	}

	if entity, ok := lookup_entity(name); ok {
		return entity.first, entity.second, cursor
	}

	if !attribute {
		longest_prefix := min(len(name) - 1, LONGEST_ENTITY_WITHOUT_SEMICOLON)
		for prefix_length := longest_prefix; prefix_length > 1; prefix_length -= 1 {
			prefix_entity, found := lookup_entity(name[:prefix_length])
			if found && prefix_entity.second == 0 {
				return prefix_entity.first, 0, prefix_length + 1
			}
		}
	}

	return '&', 0, 1
}

html_unescape :: proc(text: string, attribute: bool) -> string {
	first_ampersand := strings.index_byte(text, '&')
	if first_ampersand < 0 do return text

	builder := strings.builder_make()
	strings.write_string(&builder, text[:first_ampersand])

	position := first_ampersand
	for position < len(text) {
		if text[position] != '&' {
			strings.write_byte(&builder, text[position])
			position += 1
			continue
		}

		first_rune, second_rune, consumed := unescape_entity(text[position:], attribute)
		strings.write_rune(&builder, first_rune)
		if second_rune != 0 do strings.write_rune(&builder, second_rune)
		position += consumed
	}

	return strings.to_string(builder)
}

// Tree construction.

@(private = "file")
Mode :: enum u8 {
	In_Body,
	Text,
}

@(private = "file")
Parser :: struct {
	tokenizer:                        Tokenizer,
	token:                            Token,
	doc:                              ^Html_Node,
	open_elements, active_formatting: [dynamic]^Html_Node,
	mode:                             Mode,
	self_closing:                     bool,
	form:                             ^Html_Node,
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
top :: proc(parser: ^Parser) -> ^Html_Node {
	open_count := len(parser.open_elements)
	if open_count > 0 {
		return parser.open_elements[open_count - 1]
	}

	return parser.doc
}

@(private = "file")
stack_index :: proc(stack: [dynamic]^Html_Node, node: ^Html_Node) -> int {
	#reverse for element, i in stack {
		if element == node do return i
	}

	return -1
}

@(private = "file")
stack_remove :: proc(stack: ^[dynamic]^Html_Node, node: ^Html_Node) {
	if i := stack_index(stack^, node); i >= 0 {
		ordered_remove(stack, i)
	}
}

@(private = "file")
replace_nul :: proc(text: string) -> string {
	if strings.index_byte(text, 0) < 0 do return text

	replaced, _ := strings.replace_all(text, "\x00", "\uFFFD")
	return replaced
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
index_in_scope :: proc(parser: ^Parser, scope: Scope, tags: ..string) -> int {
	#reverse for element, i in parser.open_elements {
		tag := element.data
		if element.namespace == "" {
			for wanted in tags {
				if wanted == tag do return i
			}

			switch scope {
			case .Default:
			case .List_Item:
				if tag == "ol" || tag == "ul" {
					return -1
				}
			case .Button:
				if tag == "button" do return -1
			case .Table:
				if tag == "html" || tag == "table" || tag == "template" {
					return -1
				}
			}
		}

		if scope != .Table {
			stops: []string
			switch element.namespace {
			case "":
				stops = SCOPE_STOPS_HTML[:]
			case "math":
				stops = SCOPE_STOPS_MATH[:]
			case "svg":
				stops = SCOPE_STOPS_SVG[:]
			}

			for stop in stops {
				if stop == tag do return -1
			}
		}
	}

	return -1
}

@(private = "file")
in_scope :: proc(parser: ^Parser, scope: Scope, tags: ..string) -> bool {
	return index_in_scope(parser, scope, ..tags) != -1
}

@(private = "file")
pop_until :: proc(parser: ^Parser, scope: Scope, tags: ..string) -> bool {
	index := index_in_scope(parser, scope, ..tags)
	if index == -1 do return false

	resize(&parser.open_elements, index)
	return true
}

@(private = "file")
pop :: proc(parser: ^Parser) -> ^Html_Node {
	popped, _ := pop_safe(&parser.open_elements)

	return popped
}

@(private = "file")
generate_implied_end_tags :: proc(parser: ^Parser, exceptions: ..string) {
	implied_end_tags := []string {
		"dd",
		"dt",
		"li",
		"optgroup",
		"option",
		"p",
		"rb",
		"rp",
		"rt",
		"rtc",
	}

	index := len(parser.open_elements) - 1
	loop: for ; index >= 0; index -= 1 {
		element := parser.open_elements[index]
		if element.type != .Element do break

		if slice.contains(implied_end_tags, element.data) {
			for exception in exceptions {
				if element.data == exception {
					break loop
				}
			}
			continue
		}

		break
	}

	resize(&parser.open_elements, index + 1)
}

@(private = "file")
add_child :: proc(parser: ^Parser, node: ^Html_Node) {
	html_append_child(top(parser), node)
	if node.type == .Element {
		append(&parser.open_elements, node)
	}
}

@(private = "file")
add_text :: proc(parser: ^Parser, text: string) {
	if text == "" do return

	current := top(parser)
	last := current.last_child
	if last != nil && last.type == .Text {
		last.data = strings.concatenate({last.data, text})
		return
	}

	text_node := new(Html_Node)
	text_node.type = .Text
	text_node.data = text
	add_child(parser, text_node)
}

@(private = "file")
add_element :: proc(parser: ^Parser) {
	element := new(Html_Node)
	element.type = .Element
	element.data = parser.token.data
	element.attrs = parser.token.attrs
	add_child(parser, element)
}

@(private = "file")
attr_less :: proc(a, b: Html_Attr) -> bool {
	if a.namespace != b.namespace {
		return a.namespace < b.namespace
	}
	if a.key != b.key {
		return a.key < b.key
	}

	return a.value < b.value
}

@(private = "file")
add_formatting_element :: proc(parser: ^Parser) {
	tag := parser.token.data
	add_element(parser)
	added := top(parser)
	slice.sort_by(added.attrs[:], attr_less)

	// The Noah's Ark clause, with three per family instead of two.
	identical := 0
	#reverse for entry in parser.active_formatting {
		if entry.type == .Marker do break

		same_tag := entry.type == .Element && entry.namespace == "" && entry.data == tag
		if !same_tag do continue

		if !slice.equal(entry.attrs[:], added.attrs[:]) {
			continue
		}

		identical += 1
		if identical >= 3 do stack_remove(&parser.active_formatting, entry)
	}

	append(&parser.active_formatting, added)
}

@(private = "file")
clear_active_formatting :: proc(parser: ^Parser) {
	for len(parser.active_formatting) > 0 {
		entry := pop_safe(&parser.active_formatting) or_else nil
		if len(parser.active_formatting) == 0 || entry.type == .Marker {
			return
		}
	}
}

@(private = "file")
reconstruct_active_formatting :: proc(parser: ^Parser) {
	formatting_count := len(parser.active_formatting)
	if formatting_count == 0 do return

	entry := parser.active_formatting[formatting_count - 1]
	if entry.type == .Marker || stack_index(parser.open_elements, entry) != -1 {
		return
	}

	index := formatting_count - 1
	for entry.type != .Marker && stack_index(parser.open_elements, entry) == -1 {
		if index == 0 {
			index = -1
			break
		}

		index -= 1
		entry = parser.active_formatting[index]
	}

	for {
		index += 1
		clone := html_clone(parser.active_formatting[index])
		add_child(parser, clone)
		parser.active_formatting[index] = clone
		if index == len(parser.active_formatting) - 1 {
			break
		}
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
is_special :: proc(node: ^Html_Node) -> bool {
	switch node.namespace {
	case "", "html":
		for special in SPECIAL {
			if special == node.data do return true
		}
	case "math":
		return slice.contains(
			[]string{"mi", "mo", "mn", "ms", "mtext", "annotation-xml"},
			node.data,
		)
	case "svg":
		return slice.contains([]string{"foreignObject", "desc", "title"}, node.data)
	}

	return false
}

html_integration_point :: proc(node: ^Html_Node) -> bool {
	if node.type != .Element do return false

	switch node.namespace {
	case "math":
		if node.data == "annotation-xml" {
			for attr in node.attrs {
				is_html_encoding :=
					strings.equal_fold(attr.value, "text/html") ||
					strings.equal_fold(attr.value, "application/xhtml+xml")
				if attr.key == "encoding" && is_html_encoding {
					return true
				}
			}
		}
	case "svg":
		return slice.contains([]string{"desc", "foreignObject", "title"}, node.data)
	}

	return false
}

@(private = "file")
mathml_text_integration_point :: proc(node: ^Html_Node) -> bool {
	return(
		node.namespace == "math" &&
		slice.contains([]string{"mi", "mo", "mn", "ms", "mtext"}, node.data) \
	)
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
	for &attr in attrs {
		if math {
			if attr.key == "definitionurl" do attr.key = "definitionURL"
		} else if name, ok := SVG_ATTR_NAMES[attr.key]; ok {
			attr.key = name
		}
	}
}

@(private = "file")
adjust_foreign_attributes :: proc(attrs: []Html_Attr) {
	foreign_keys := []string {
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
	}

	for &attr in attrs {
		if attr.key == "" || attr.key[0] != 'x' {
			continue
		}
		if !slice.contains(foreign_keys, attr.key) {
			continue
		}

		colon := strings.index_byte(attr.key, ':')
		attr.namespace = attr.key[:colon]
		attr.key = attr.key[colon + 1:]
	}
}

// in_foreign_content: the fragment's context is <body>, so the bottom of the stack is HTML.
@(private = "file")
in_foreign_content :: proc(parser: ^Parser) -> bool {
	if len(parser.open_elements) <= 1 do return false

	current := top(parser)
	if current.namespace == "" do return false

	token_type := parser.token.type
	token_data := parser.token.data

	if mathml_text_integration_point(current) {
		is_html_start_tag :=
			token_type == .Start_Tag && token_data != "mglyph" && token_data != "malignmark"
		if is_html_start_tag do return false
		if token_type == .Text do return false
	}

	in_annotation_xml := current.namespace == "math" && current.data == "annotation-xml"
	if in_annotation_xml && token_type == .Start_Tag && token_data == "svg" {
		return false
	}

	is_start_or_text := token_type == .Start_Tag || token_type == .Text
	if html_integration_point(current) && is_start_or_text do return false

	return token_type != .Error
}

@(private = "file")
parse_foreign_content :: proc(parser: ^Parser) -> bool {
	#partial switch parser.token.type {
	case .Text:
		add_text(parser, replace_nul(parser.token.data))

	case .Comment:
		comment := new(Html_Node)
		comment.type = .Comment
		comment.data = parser.token.data
		add_child(parser, comment)

	case .Start_Tag:
		breaks_out := false
		for breakout_tag in BREAKOUT {
			if breakout_tag == parser.token.data {
				breaks_out = true
			}
		}

		if parser.token.data == "font" {
			for attr in parser.token.attrs {
				if slice.contains([]string{"color", "face", "size"}, attr.key) {
					breaks_out = true
					break
				}
			}
		}

		if breaks_out {
			#reverse for element, i in parser.open_elements {
				is_html_point :=
					element.namespace == "" ||
					html_integration_point(element) ||
					mathml_text_integration_point(element)
				if is_html_point {
					resize(&parser.open_elements, i + 1)
					break
				}
			}

			return in_body(parser)
		}

		current := top(parser)
		switch current.namespace {
		case "math":
			adjust_attribute_names(parser.token.attrs[:], true)
		case "svg":
			if svg_name, ok := SVG_TAG_NAMES[parser.token.data]; ok {
				parser.token.data = svg_name
			}
			adjust_attribute_names(parser.token.attrs[:], false)
		}

		adjust_foreign_attributes(parser.token.attrs[:])
		namespace := current.namespace
		add_element(parser)
		added := top(parser)
		added.namespace = namespace

		// Don't let the tokenizer go into raw text mode in foreign content (e.g. an SVG <title>).
		parser.tokenizer.raw_tag = ""
		if parser.self_closing {
			pop(parser)
			parser.self_closing = false
		}

	case .End_Tag:
		current := top(parser)
		if strings.equal_fold(current.data, parser.token.data) {
			pop(parser)
			return true
		}

		#reverse for element, i in parser.open_elements {
			if strings.equal_fold(element.data, parser.token.data) {
				resize(&parser.open_elements, i)
				return true
			}
			if i > 0 && parser.open_elements[i - 1].namespace == "" {
				break
			}
		}

		return in_body(parser)
	}

	return true
}

@(private = "file")
parse_raw_text_element :: proc(parser: ^Parser) {
	add_element(parser)
	parser.mode = .Text
}

@(private = "file")
text_mode :: proc(parser: ^Parser) -> bool {
	#partial switch parser.token.type {
	case .Error:
		pop(parser)

	case .Text:
		text := parser.token.data
		current := top(parser)
		if current.data == "textarea" && current.first_child == nil {
			text = strings.trim_prefix(text, "\r")
			text = strings.trim_prefix(text, "\n")
		}
		if text != "" do add_text(parser, text)

		return true

	case .End_Tag:
		pop(parser)
	}

	parser.mode = .In_Body
	return parser.token.type == .End_Tag
}

@(private = "file")
parse_implied :: proc(parser: ^Parser, type: Token_Type, data: string) {
	saved_token := parser.token
	saved_self_closing := parser.self_closing

	parser.token = Token {
		type = type,
		data = data,
	}
	parser.self_closing = false
	parse_current(parser)

	parser.token = saved_token
	parser.self_closing = saved_self_closing
}

@(private = "file")
in_body :: proc(parser: ^Parser) -> bool {
	tag := parser.token.data
	#partial switch parser.token.type {
	case .Text:
		text := parser.token.data
		current := top(parser)
		in_pre := (current.data == "pre" || current.data == "listing") && current.namespace == ""
		if in_pre && current.first_child == nil {
			// Ignore a newline at the start of a <pre> block.
			text = strings.trim_prefix(text, "\r")
			text = strings.trim_prefix(text, "\n")
		}

		if strings.index_byte(text, 0) >= 0 {
			text, _ = strings.remove_all(text, "\x00")
		}
		if text == "" do return true

		reconstruct_active_formatting(parser)
		add_text(parser, text)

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
			is_table_part := !slice.contains(
				[]string{"html", "body", "frameset", "head", "frame"},
				tag,
			)
			if is_table_part && in_scope(parser, .Table, "table") {
				table_start_tag(parser)
			}

		case "base", "basefont", "bgsound", "link", "meta":
			add_element(parser)
			pop(parser)
			parser.self_closing = false

		case "noframes", "script", "style", "title":
			parse_raw_text_element(parser)
		case "template":
			add_element(parser)
			append(&parser.active_formatting, &scope_marker)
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
			pop_until(parser, .Button, "p")
			add_element(parser)
		case "h1", "h2", "h3", "h4", "h5", "h6":
			pop_until(parser, .Button, "p")
			current := top(parser)
			is_heading :=
				slice.contains([]string{"h1", "h2", "h3", "h4", "h5", "h6"}, current.data) &&
				current.namespace == ""
			if is_heading do pop(parser)
			add_element(parser)

		case "pre", "listing", "plaintext":
			pop_until(parser, .Button, "p")
			add_element(parser)
		case "form":
			if parser.form != nil do return true

			pop_until(parser, .Button, "p")
			add_element(parser)
			parser.form = top(parser)

		case "li", "dd", "dt":
			#reverse for element, i in parser.open_elements {
				same_item := element.data == "dd" || element.data == "dt"
				if tag == "li" {
					same_item = element.data == "li"
				}

				if same_item {
					resize(&parser.open_elements, i)
				} else if slice.contains([]string{"address", "div", "p"}, element.data) ||
				   !is_special(element) {
					continue
				}
				break
			}

			pop_until(parser, .Button, "p")
			add_element(parser)

		case "button":
			if in_scope(parser, .Default, "button") {
				generate_implied_end_tags(parser)
				pop_until(parser, .Default, "button")
			}

			reconstruct_active_formatting(parser)
			add_element(parser)

		case "a":
			#reverse for entry in parser.active_formatting {
				if entry.type == .Marker {
					break
				}
				if entry.type == .Element && entry.data == "a" {
					end_tag_formatting(parser, "a")
					stack_remove(&parser.open_elements, entry)
					stack_remove(&parser.active_formatting, entry)
					break
				}
			}

			reconstruct_active_formatting(parser)
			add_formatting_element(parser)

		case "b", "big", "code", "em", "font", "i", "s", "small", "strike", "strong", "tt", "u":
			reconstruct_active_formatting(parser)
			add_formatting_element(parser)
		case "nobr":
			reconstruct_active_formatting(parser)
			if in_scope(parser, .Default, "nobr") {
				end_tag_formatting(parser, "nobr")
				reconstruct_active_formatting(parser)
			}
			add_formatting_element(parser)

		case "applet", "marquee", "object":
			reconstruct_active_formatting(parser)
			add_element(parser)
			append(&parser.active_formatting, &scope_marker)

		case "table":
			pop_until(parser, .Button, "p")
			add_element(parser)
		case "area", "br", "embed", "img", "keygen", "wbr", "input":
			if tag == "input" do pop_until(parser, .Default, "select")
			reconstruct_active_formatting(parser)
			add_element(parser)
			pop(parser)
			parser.self_closing = false

		case "param", "source", "track":
			add_element(parser)
			pop(parser)
			parser.self_closing = false

		case "hr":
			if in_scope(parser, .Button, "p") {
				generate_implied_end_tags(parser, "p")
				pop_until(parser, .Default, "p")
			}
			if in_scope(parser, .Default, "select") {
				generate_implied_end_tags(parser)
			}
			add_element(parser)
			pop(parser)
			parser.self_closing = false

		case "image":
			parser.token.data = "img"
			return false
		case "textarea":
			add_element(parser)
			parser.mode = .Text
		case "xmp":
			pop_until(parser, .Button, "p")
			reconstruct_active_formatting(parser)
			parse_raw_text_element(parser)

		case "iframe", "noembed", "noscript":
			parse_raw_text_element(parser)
		case "select":
			if pop_until(parser, .Default, "select") do return true

			reconstruct_active_formatting(parser)
			add_element(parser)

		case "option", "optgroup":
			if in_scope(parser, .Default, "select") {
				if tag == "option" {
					generate_implied_end_tags(parser, "optgroup")
				} else {
					generate_implied_end_tags(parser)
				}
			} else if top(parser).data == "option" {
				pop(parser)
			}

			reconstruct_active_formatting(parser)
			add_element(parser)

		case "rb", "rtc":
			if in_scope(parser, .Default, "ruby") {
				generate_implied_end_tags(parser)
			}
			add_element(parser)
		case "rp", "rt":
			if in_scope(parser, .Default, "ruby") {
				generate_implied_end_tags(parser, "rtc")
			}
			add_element(parser)
		case "math", "svg":
			reconstruct_active_formatting(parser)
			adjust_attribute_names(parser.token.attrs[:], tag == "math")
			adjust_foreign_attributes(parser.token.attrs[:])
			add_element(parser)
			added := top(parser)
			added.namespace = tag
			if parser.self_closing {
				pop(parser)
				parser.self_closing = false
			}

		case:
			reconstruct_active_formatting(parser)
			add_element(parser)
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
			if !in_scope(parser, .Default, tag) do return true

			generate_implied_end_tags(parser)
			pop_until(parser, .Default, tag)

		case "form":
			form := parser.form
			parser.form = nil
			form_index := index_in_scope(parser, .Default, "form")
			if form == nil || form_index == -1 {
				return true
			}
			if parser.open_elements[form_index] != form do return true


			generate_implied_end_tags(parser)
			stack_remove(&parser.open_elements, form)

		case "p":
			if !in_scope(parser, .Button, "p") {
				parse_implied(parser, .Start_Tag, "p")
			}
			pop_until(parser, .Button, "p")
		case "li":
			pop_until(parser, .List_Item, "li")
		case "dd", "dt":
			pop_until(parser, .Default, tag)
		case "h1", "h2", "h3", "h4", "h5", "h6":
			pop_until(parser, .Default, "h1", "h2", "h3", "h4", "h5", "h6")
		case "a",
		     "b",
		     "big",
		     "code",
		     "em",
		     "font",
		     "i",
		     "nobr",
		     "s",
		     "small",
		     "strike",
		     "strong",
		     "tt",
		     "u":
			end_tag_formatting(parser, tag)
		case "applet", "marquee", "object", "template":
			if pop_until(parser, .Default, tag) do clear_active_formatting(parser)
		case "br":
			parser.token.type = .Start_Tag
			return false
		case "table", "caption", "tbody", "tfoot", "thead", "tr":
			pop_until(parser, .Table, tag)
		case "td", "th":
			if pop_until(parser, .Table, tag) do clear_active_formatting(parser)
		case:
			end_tag_other(parser, tag)
		}

	case .Comment:
		comment := new(Html_Node)
		comment.type = .Comment
		comment.data = parser.token.data
		add_child(parser, comment)
	}

	return true
}

// table_start_tag adds a table part inside an open table, with the implied parts around it.
@(private = "file")
table_start_tag :: proc(parser: ^Parser) {
	tag := parser.token.data

	add_implied :: proc(parser: ^Parser, data: string) {
		element := new(Html_Node)
		element.type = .Element
		element.data = data
		add_child(parser, element)
	}

	clear_to :: proc(parser: ^Parser, tags: ..string) {
		for len(parser.open_elements) > 1 && !slice.contains(tags, top(parser).data) {
			pop(parser)
		}
	}

	switch tag {
	case "caption", "colgroup", "tbody", "tfoot", "thead":
		clear_to(parser, "table")
		add_element(parser)
		if tag == "caption" do append(&parser.active_formatting, &scope_marker)

	case "col":
		if top(parser).data != "colgroup" {
			clear_to(parser, "table")
			add_implied(parser, "colgroup")
		}
		add_element(parser)
		pop(parser)

	case "tr":
		if pop_until(parser, .Table, "td", "th") do clear_active_formatting(parser)
		clear_to(parser, "tbody", "tfoot", "thead", "table")
		if top(parser).data == "table" do add_implied(parser, "tbody")
		add_element(parser)

	case "td", "th":
		if pop_until(parser, .Table, "td", "th") do clear_active_formatting(parser)
		clear_to(parser, "tr", "tbody", "tfoot", "thead", "table")
		if top(parser).data == "table" do add_implied(parser, "tbody")
		if top(parser).data != "tr" do add_implied(parser, "tr")
		add_element(parser)
		append(&parser.active_formatting, &scope_marker)
	}
}

@(private = "file")
end_tag_other :: proc(parser: ^Parser, tag: string) {
	#reverse for element, i in parser.open_elements {
		if element.namespace == "" && element.data == tag {
			resize(&parser.open_elements, i)
			break
		}
		if is_special(element) do break
	}
}

// end_tag_formatting is the adoption agency algorithm.
@(private = "file")
end_tag_formatting :: proc(parser: ^Parser, tag: string) {
	OUTER_LOOP_LIMIT :: 8
	INNER_LOOP_LIMIT :: 3

	current := top(parser)
	if current.data == tag && stack_index(parser.active_formatting, current) == -1 {
		pop(parser)
		return
	}

	for _ in 0 ..< OUTER_LOOP_LIMIT {
		formatting: ^Html_Node
		#reverse for entry in parser.active_formatting {
			if entry.type == .Marker do break

			if entry.data == tag {
				formatting = entry
				break
			}
		}

		if formatting == nil {
			end_tag_other(parser, tag)
			return
		}

		formatting_index := stack_index(parser.open_elements, formatting)
		if formatting_index == -1 {
			stack_remove(&parser.active_formatting, formatting)
			return
		}
		if !in_scope(parser, .Default, tag) do return

		furthest: ^Html_Node
		for element in parser.open_elements[formatting_index:] {
			if is_special(element) {
				furthest = element
				break
			}
		}

		if furthest == nil {
			popped := pop(parser)
			for popped != formatting {
				popped = pop(parser)
			}
			stack_remove(&parser.active_formatting, popped)
			return
		}

		common := parser.open_elements[formatting_index - 1]
		bookmark := stack_index(parser.active_formatting, formatting)
		last := furthest
		node := furthest
		node_index := stack_index(parser.open_elements, node)
		inner_count := 0
		for {
			inner_count += 1
			node_index -= 1
			node = parser.open_elements[node_index]
			if node == formatting do break

			node_formatting_index := stack_index(parser.active_formatting, node)
			if inner_count > INNER_LOOP_LIMIT && node_formatting_index > -1 {
				stack_remove(&parser.active_formatting, node)
				if node_formatting_index <= bookmark do bookmark -= 1
				continue
			}

			if stack_index(parser.active_formatting, node) == -1 {
				stack_remove(&parser.open_elements, node)
				continue
			}

			clone := html_clone(node)
			active_index := stack_index(parser.active_formatting, node)
			parser.active_formatting[active_index] = clone
			open_index := stack_index(parser.open_elements, node)
			parser.open_elements[open_index] = clone
			node = clone

			if last == furthest {
				bookmark = stack_index(parser.active_formatting, node) + 1
			}
			if last.parent != nil {
				html_remove_child(last.parent, last)
			}
			html_append_child(node, last)
			last = node
		}

		if last.parent != nil do html_remove_child(last.parent, last)
		html_append_child(common, last)

		formatting_clone := html_clone(formatting)
		for child := furthest.first_child; child != nil; {
			following := child.next_sibling
			html_remove_child(furthest, child)
			html_append_child(formatting_clone, child)
			child = following
		}
		html_append_child(furthest, formatting_clone)

		old_bookmark := stack_index(parser.active_formatting, formatting)
		if old_bookmark != -1 && old_bookmark < bookmark {
			bookmark -= 1
		}
		stack_remove(&parser.active_formatting, formatting)
		inject_at(&parser.active_formatting, bookmark, formatting_clone)

		stack_remove(&parser.open_elements, formatting)
		furthest_index := stack_index(parser.open_elements, furthest)
		inject_at(&parser.open_elements, furthest_index + 1, formatting_clone)
	}
}

@(private = "file")
parse_current :: proc(parser: ^Parser) {
	if parser.token.type == .Self_Closing {
		parser.self_closing = true
		parser.token.type = .Start_Tag
	}

	consumed := false
	for !consumed {
		if in_foreign_content(parser) {
			consumed = parse_foreign_content(parser)
		} else if parser.mode == .Text {
			consumed = text_mode(parser)
		} else {
			consumed = in_body(parser)
		}
	}

	parser.self_closing = false
}

// html_parse_fragment parses src as the content of a <body>, returning its top-level nodes.
html_parse_fragment :: proc(src: string) -> ([dynamic]^Html_Node, string) {
	MAX_OPEN_ELEMENTS :: 4 * MAX_DEPTH

	parser := Parser {
		tokenizer = {input = src},
		doc = new(Html_Node),
	}

	root := new(Html_Node)
	root.type = .Element
	root.data = "html"
	html_append_child(parser.doc, root)
	append(&parser.open_elements, root)

	check: Html_Check
	check.source = src
	svgs: [dynamic]Written_Svg
	for {
		top_node := top(&parser)
		parser.tokenizer.allow_cdata = top_node != nil && top_node.namespace != ""
		next(&parser.tokenizer)
		parser.token = token(&parser.tokenizer)

		raw := parser.tokenizer.raw
		check_token(&check, parser.token, raw.start, raw.end, parser.tokenizer.duplicate_attr)
		parse_current(&parser)
		if parser.token.type == .Error {
			break
		}
		if len(parser.open_elements) > MAX_OPEN_ELEMENTS {
			return nil, limit_error(
				"elements nest more than %d levels deep; flatten the structure",
				MAX_DEPTH,
			)
		}

		opens_svg := parser.token.type == .Start_Tag && parser.token.data == "svg"
		if opens_svg && drawing_only() && check.problem == "" {
			if svg, ok := written_svg(top(&parser), src, raw.end); ok {
				append(&svgs, svg)
				if svg_drawn_known(svg.node.svg_inner) do parser.tokenizer.raw.end = svg.inner_end
			}
		}
	}

	nodes: [dynamic]^Html_Node
	for child := root.first_child; child != nil; {
		following := child.next_sibling
		html_remove_child(root, child)
		append(&nodes, child)
		child = following
	}

	problem := check_end(&check, nodes[:])
	for svg in svgs {
		if svg.node.at.close_start != svg.inner_end do svg.node.svg_inner = ""
	}

	return nodes, problem
}

@(private = "file")
Written_Svg :: struct {
	node:      ^Html_Node,
	inner_end: int,
}

// written_svg finds what the svg just opened holds, up to inner_end. It leaves out those with an
// svg or an id inside, which count for more than how it draws, and those with a var(), which draw
// differently in light and dark.
@(private = "file")
written_svg :: proc(node: ^Html_Node, src: string, start: int) -> (Written_Svg, bool) {
	if node.data != "svg" || node.first_child != nil do return {}, false

	end := start
	for {
		next_tag := strings.index_byte(src[end:], '<')
		if next_tag < 0 do return {}, false

		end += next_tag
		if strings.has_prefix(src[end:], "</svg>") do break
		if strings.has_prefix(src[end:], "<svg") do return {}, false

		end += 1
	}

	inner := src[start:end]
	if inner == "" do return {}, false
	if !svg_drawn_known(inner) {
		if strings.contains(inner, "id=") || strings.contains(inner, "var(") do return {}, false
	}

	node.svg_inner = inner
	return Written_Svg{node, end}, true
}

@(private = "file")
Html_Check :: struct {
	source:       string,
	open:         [dynamic]int,
	foreign_open: int,
	written:      [dynamic]Written_Element,
	problem:      string,
}

@(private = "file")
Written_Element :: struct {
	tag, parent: string,
	depth:       int,
	at:          Source_Span,
	// implicit marks the tbody a browser adds around rows written directly in a table.
	implicit:    bool,
}

@(private = "file")
check_token :: proc(
	check: ^Html_Check,
	current_token: Token,
	at, end: int,
	duplicate_attr: string,
) {
	if check.problem != "" do return

	in_foreign := check.foreign_open > 0
	tag := current_token.data

	#partial switch current_token.type {
	case .Start_Tag, .Self_Closing:
		if duplicate_attr != "" {
			check.problem = fmt.aprintf(
				"%s: <%s> sets %s twice; keep one",
				html_where(check.source, at),
				tag,
				duplicate_attr,
			)
			return
		}

		// A browser closes an implicit tbody when a row group starts, and an implicit colgroup when
		// anything but a column does. It adds a tbody around rows written directly in a table, and a
		// colgroup around columns.
		if n := len(check.open); n > 0 && check.written[check.open[n - 1]].implicit {
			implicit_tag := check.written[check.open[n - 1]].tag
			if tag == "thead" ||
			   tag == "tbody" ||
			   tag == "tfoot" ||
			   (implicit_tag == "colgroup" && tag != "col") {
				resize(&check.open, n - 1)
			}
		}
		if n := len(check.open);
		   n > 0 &&
		   (tag == "tr" || tag == "col") &&
		   check.written[check.open[n - 1]].tag == "table" {
			group := "tbody" if tag == "tr" else "colgroup"
			append(
				&check.written,
				Written_Element {
					tag = group,
					parent = "<table>",
					depth = n,
					at = {at, at, at, at},
					implicit = true,
				},
			)
			append(&check.open, len(check.written) - 1)
		}

		parent := "the frame"
		depth := len(check.open)
		if len(check.open) > 0 {
			parent_tag := check.written[check.open[len(check.open) - 1]].tag
			parent = strings.concatenate({"<", parent_tag, ">"})
		}

		written := Written_Element {
			tag    = tag,
			parent = parent,
			depth  = depth,
			at     = {at, end, end, end},
		}
		append(&check.written, written)

		if html_is_void(tag) do return

		is_self_closing := current_token.type == .Self_Closing
		may_close_itself := in_foreign || tag == "svg" || tag == "math"
		if is_self_closing && !may_close_itself {
			check.problem = fmt.aprintf(
				"%s: <%s/> does not close itself in HTML; write <%s></%s>",
				html_where(check.source, at),
				tag,
				tag,
				tag,
			)
			return
		}
		if is_self_closing do return

		append(&check.open, len(check.written) - 1)
		if tag == "svg" || tag == "math" {
			check.foreign_open += 1
		}

	case .End_Tag:
		if html_is_void(tag) {
			check.problem = fmt.aprintf(
				"%s: </%s> closes nothing: <%s> has no end tag",
				html_where(check.source, at),
				tag,
				tag,
			)
			return
		}
		if len(check.open) == 0 {
			check.problem = fmt.aprintf(
				"%s: </%s> closes nothing: no <%s> is open",
				html_where(check.source, at),
				tag,
				tag,
			)
			return
		}

		for len(check.open) > 0 && check.written[check.open[len(check.open) - 1]].implicit {
			resize(&check.open, len(check.open) - 1)
		}
		if len(check.open) == 0 {
			check.problem = fmt.aprintf(
				"%s: </%s> closes nothing: no <%s> is open",
				html_where(check.source, at),
				tag,
				tag,
			)
			return
		}

		last_open_index := check.open[len(check.open) - 1]
		last := &check.written[last_open_index]
		if strings.equal_fold(last.tag, tag) {
			last.at.close_start = at
			last.at.end = end
			resize(&check.open, len(check.open) - 1)
			if last.tag == "svg" || last.tag == "math" {
				check.foreign_open -= 1
			}
			return
		}

		for open_index in check.open {
			if strings.equal_fold(check.written[open_index].tag, tag) {
				check.problem = fmt.aprintf(
					"%s: </%s> comes while <%s> (%s) is still open; close the <%s> first",
					html_where(check.source, at),
					tag,
					last.tag,
					html_where(check.source, last.at.start),
					last.tag,
				)
				return
			}
		}

		check.problem = fmt.aprintf(
			"%s: </%s> closes nothing: no <%s> is open",
			html_where(check.source, at),
			tag,
			tag,
		)
	}
}

@(private = "file")
check_end :: proc(check: ^Html_Check, nodes: []^Html_Node) -> string {
	if check.problem != "" do return check.problem

	for len(check.open) > 0 && check.written[check.open[len(check.open) - 1]].implicit {
		resize(&check.open, len(check.open) - 1)
	}
	if len(check.open) > 0 {
		unclosed_index := check.open[len(check.open) - 1]
		unclosed := check.written[unclosed_index]
		return fmt.aprintf(
			"%s: <%s> is never closed; add </%s>",
			html_where(check.source, unclosed.at.start),
			unclosed.tag,
			unclosed.tag,
		)
	}

	Built :: struct {
		node:  ^Html_Node,
		depth: int,
	}

	collect_elements :: proc(built: ^[dynamic]Built, node: ^Html_Node, depth: int) {
		if node.type != .Element do return

		append(built, Built{node, depth})
		for child := node.first_child; child != nil; child = child.next_sibling {
			collect_elements(built, child, depth + 1)
		}
	}

	built: [dynamic]Built
	for node in nodes {
		collect_elements(&built, node, 0)
	}

	for written, i in check.written {
		built_matches := false
		if i < len(built) {
			same_tag := strings.equal_fold(built[i].node.data, written.tag)
			built_matches = same_tag && built[i].depth == written.depth
		}

		if built_matches {
			built[i].node.at = written.at
			continue
		}

		return fmt.aprintf(
			"%s: <%s> can't go in %s here: an HTML parser would move or close elements around it, so the result would not be what is written. Restructure it, such as a <div> in place of a <p> or <a> that holds blocks",
			html_where(check.source, written.at.start),
			written.tag,
			written.parent,
		)
	}

	if len(built) > len(check.written) {
		added := built[len(check.written)].node
		return fmt.aprintf(
			"the HTML parser added <%s>, which is not written; write the full structure",
			added.data,
		)
	}

	return ""
}


html_where :: proc(src: string, at: int) -> string {
	line := 1
	column := 1
	for char, i in src {
		if i >= at do break

		if char == '\n' {
			line += 1
			column = 1
		} else {
			column += 1
		}
	}

	return fmt.aprintf("line %d, col %d", line, column)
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
	if len(tag) < 2 || len(tag) > 6 do return false

	for void_tag in HTML_VOID {
		if void_tag == tag do return true
	}

	return false
}

html_escape :: proc(builder: ^strings.Builder, text: string) {
	for i in 0 ..< len(text) {
		switch text[i] {
		case '&':
			strings.write_string(builder, "&amp;")
		case '\'':
			strings.write_string(builder, "&#39;")
		case '<':
			strings.write_string(builder, "&lt;")
		case '>':
			strings.write_string(builder, "&gt;")
		case '"':
			strings.write_string(builder, "&#34;")
		case '\r':
			strings.write_string(builder, "&#13;")
		case:
			strings.write_byte(builder, text[i])
		}
	}
}

@(private = "file")
escape_comment :: proc(builder: ^strings.Builder, text: string) {
	for i in 0 ..< len(text) {
		switch text[i] {
		case '&':
			strings.write_string(builder, "&amp;")
		case '>':
			if i > 0 && text[i - 1] != '!' && text[i - 1] != '-' {
				strings.write_byte(builder, '>')
			} else {
				strings.write_string(builder, "&gt;")
			}

		case:
			strings.write_byte(builder, text[i])
		}
	}
}

@(private = "file")
child_text_literal :: proc(node: ^Html_Node) -> bool {
	if node.namespace != "" do return false

	raw_text_tags := []string {
		"iframe",
		"noembed",
		"noframes",
		"noscript",
		"plaintext",
		"script",
		"style",
		"xmp",
	}
	if !slice.contains(raw_text_tags, node.data) {
		return false
	}

	for ancestor := node.parent; ancestor != nil; ancestor = ancestor.parent {
		if ancestor.namespace != "" {
			if !html_integration_point(ancestor) do return false

			break
		}
	}

	return true
}

// html_render writes node as x/net/html's Render does.
html_render :: proc(builder: ^strings.Builder, node: ^Html_Node) -> string {
	stop: bool
	return render_node(builder, node, &stop)
}

// render_node sets stop after a <plaintext>, which ends the output.
@(private = "file")
render_node :: proc(builder: ^strings.Builder, node: ^Html_Node, stop: ^bool) -> string {
	switch node.type {
	case .Text:
		html_escape(builder, node.data)
		return ""
	case .Comment:
		strings.write_string(builder, "<!--")
		escape_comment(builder, node.data)
		strings.write_string(builder, "-->")
		return ""

	case .Doctype:
		strings.write_string(builder, "<!DOCTYPE ")
		html_escape(builder, node.data)
		strings.write_byte(builder, '>')
		return ""

	case .Marker:
		return "html: unknown node type"
	case .Element:
	}

	strings.write_byte(builder, '<')
	strings.write_string(builder, node.data)

	for attr in node.attrs {
		strings.write_byte(builder, ' ')
		if attr.namespace != "" {
			strings.write_string(builder, attr.namespace)
			strings.write_byte(builder, ':')
		}
		strings.write_string(builder, attr.key)
		strings.write_string(builder, `="`)
		html_escape(builder, attr.value)
		strings.write_byte(builder, '"')
	}

	if html_is_void(node.data) {
		if node.first_child != nil {
			return fmt.aprintf("html: void element <%s> has child nodes", node.data)
		}

		strings.write_string(builder, "/>")
		return ""
	}

	strings.write_byte(builder, '>')

	first_child := node.first_child
	starts_with_newline :=
		first_child != nil &&
		first_child.type == .Text &&
		strings.has_prefix(first_child.data, "\n")
	drops_newline := slice.contains([]string{"pre", "listing", "textarea"}, node.data)
	if starts_with_newline && drops_newline {
		strings.write_byte(builder, '\n')
	}

	literal := child_text_literal(node)

	for child := node.first_child; child != nil; child = child.next_sibling {
		if literal && child.type == .Text {
			strings.write_string(builder, child.data)
		} else {
			if err := render_node(builder, child, stop); err != "" {
				return err
			}
			if stop^ do return ""
		}
	}

	if literal && node.data == "plaintext" {
		stop^ = true
		return ""
	}

	strings.write_string(builder, "</")
	strings.write_string(builder, node.data)
	strings.write_byte(builder, '>')

	return ""
}
