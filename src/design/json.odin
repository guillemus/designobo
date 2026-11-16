#+feature dynamic-literals
package design

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

// A JSON value tree for reading documents, and a writer that writes JSON the way Go's
// encoding/json did (without HTML escaping), so stored documents keep their exact bytes.

Json :: union {
	Json_Null,
	bool,
	Json_Number,
	string,
	^Json_Array,
	^Json_Object,
}

Json_Null :: struct {}

Json_Number :: struct {
	text:  string,
	value: f64,
}

Json_Array :: struct {
	items: [dynamic]Json,
}

Json_Object :: struct {
	keys: [dynamic]string,
	vals: [dynamic]Json,
}

json_get :: proc(o: ^Json_Object, key: string) -> (Json, bool) {
	if o == nil do return nil, false
	// The last of a repeated key wins, as in encoding/json.
	#reverse for k, i in o.keys do if k == key do return o.vals[i], true
	return nil, false
}

Json_Reader :: struct {
	s:   string,
	i:   int,
	err: string,
}

json_parse :: proc(s: string) -> (Json, string) {
	p := Json_Reader {
		s = s,
	}
	v := json_read_value(&p)
	if p.err != "" do return nil, p.err
	json_skip_space(&p)
	if p.i != len(s) do return nil, "invalid character after top-level value"
	return v, ""
}

@(private = "file")
json_skip_space :: proc(p: ^Json_Reader) {
	for p.i < len(p.s) && (p.s[p.i] == ' ' || p.s[p.i] == '\n' || p.s[p.i] == '\t' || p.s[p.i] == '\r') do p.i += 1
}

@(private = "file")
json_fail :: proc(p: ^Json_Reader, msg: string) -> Json {
	if p.err == "" do p.err = msg
	p.i = len(p.s)
	return nil
}

@(private = "file")
json_read_value :: proc(p: ^Json_Reader) -> Json {
	json_skip_space(p)
	if p.i >= len(p.s) do return json_fail(p, "unexpected end of JSON input")
	switch p.s[p.i] {
	case '{':
		p.i += 1
		o := new(Json_Object)
		json_skip_space(p)
		if p.i < len(p.s) && p.s[p.i] == '}' {
			p.i += 1
			return o
		}
		for p.err == "" {
			json_skip_space(p)
			if p.i >= len(p.s) || p.s[p.i] != '"' do return json_fail(p, "invalid character looking for beginning of object key string")
			k := json_read_string(p)
			json_skip_space(p)
			if p.i >= len(p.s) || p.s[p.i] != ':' do return json_fail(p, "invalid character after object key")
			p.i += 1
			v := json_read_value(p)
			append(&o.keys, k)
			append(&o.vals, v)
			json_skip_space(p)
			if p.i < len(p.s) && p.s[p.i] == ',' {
				p.i += 1
				continue
			}
			if p.i < len(p.s) && p.s[p.i] == '}' {
				p.i += 1
				break
			}
			return json_fail(p, "invalid character after object key:value pair")
		}
		return o
	case '[':
		p.i += 1
		a := new(Json_Array)
		json_skip_space(p)
		if p.i < len(p.s) && p.s[p.i] == ']' {
			p.i += 1
			return a
		}
		for p.err == "" {
			append(&a.items, json_read_value(p))
			json_skip_space(p)
			if p.i < len(p.s) && p.s[p.i] == ',' {
				p.i += 1
				continue
			}
			if p.i < len(p.s) && p.s[p.i] == ']' {
				p.i += 1
				break
			}
			return json_fail(p, "invalid character after array element")
		}
		return a
	case '"':
		return json_read_string(p)
	case 't':
		return json_read_word(p, "true", true)
	case 'f':
		return json_read_word(p, "false", false)
	case 'n':
		if has_prefix(p.s[p.i:], "null") {
			p.i += 4
			return Json_Null{}
		}
		return json_fail(p, "invalid character in literal null")
	}
	start := p.i
	if p.i < len(p.s) && p.s[p.i] == '-' do p.i += 1
	for p.i < len(p.s) {
		c := p.s[p.i]
		if c >= '0' && c <= '9' || c == '.' || c == 'e' || c == 'E' || c == '+' || c == '-' do p.i += 1
		else do break
	}
	text := p.s[start:p.i]
	v, ok := parse_float(text)
	if !ok || text == "" do return json_fail(p, fmt.aprintf("invalid character %q looking for beginning of value", p.s[start] if start < len(p.s) else ' '))
	return Json_Number{text, v}
}

@(private = "file")
json_read_word :: proc(p: ^Json_Reader, word: string, v: bool) -> Json {
	if has_prefix(p.s[p.i:], word) {
		p.i += len(word)
		return v
	}
	return json_fail(p, "invalid literal")
}

@(private = "file")
json_read_string :: proc(p: ^Json_Reader) -> string {
	p.i += 1
	start := p.i
	plain := true
	for p.i < len(p.s) {
		c := p.s[p.i]
		if c == '"' do break
		if c == '\\' {
			plain = false
			p.i += 2
			continue
		}
		if c < 0x20 {
			json_fail(p, "invalid character in string literal")
			return ""
		}
		p.i += 1
	}
	if p.i >= len(p.s) {
		json_fail(p, "unexpected end of JSON input")
		return ""
	}
	raw := p.s[start:p.i]
	p.i += 1
	if plain do return raw
	b := strings.builder_make()
	for i := 0; i < len(raw); i += 1 {
		c := raw[i]
		if c != '\\' {
			strings.write_byte(&b, c)
			continue
		}
		i += 1
		if i >= len(raw) do break
		switch raw[i] {
		case '"':
			strings.write_byte(&b, '"')
		case '\\':
			strings.write_byte(&b, '\\')
		case '/':
			strings.write_byte(&b, '/')
		case 'b':
			strings.write_byte(&b, '\b')
		case 'f':
			strings.write_byte(&b, '\f')
		case 'n':
			strings.write_byte(&b, '\n')
		case 'r':
			strings.write_byte(&b, '\r')
		case 't':
			strings.write_byte(&b, '\t')
		case 'u':
			r, n := json_hex4(raw[i + 1:])
			i += n
			if r >= 0xd800 && r < 0xdc00 && i + 2 < len(raw) && raw[i + 1] == '\\' && raw[i + 2] == 'u' {
				r2, n2 := json_hex4(raw[i + 3:])
				if r2 >= 0xdc00 && r2 < 0xe000 {
					r = (r - 0xd800) << 10 + (r2 - 0xdc00) + 0x10000
					i += 2 + n2
				} else {
					r = utf8.RUNE_ERROR
				}
			} else if r >= 0xd800 && r < 0xe000 {
				r = utf8.RUNE_ERROR
			}
			strings.write_rune(&b, r)
		case:
			json_fail(p, "invalid escape in string literal")
			return ""
		}
	}
	return strings.to_string(b)
}

@(private = "file")
json_hex4 :: proc(s: string) -> (rune, int) {
	if len(s) < 4 do return utf8.RUNE_ERROR, len(s)
	r: rune
	for i in 0 ..< 4 {
		c := s[i]
		d: rune
		switch c {
		case '0' ..= '9':
			d = rune(c - '0')
		case 'a' ..= 'f':
			d = rune(c - 'a' + 10)
		case 'A' ..= 'F':
			d = rune(c - 'A' + 10)
		case:
			return utf8.RUNE_ERROR, 4
		}
		r = r << 4 | d
	}
	return r, 4
}

// Writing.

Json_Writer :: struct {
	b:     strings.Builder,
	// first marks that the current object or array has no member yet.
	first:     [dynamic]bool,
	// after_key: the next value is a member's, written right after its key.
	after_key: bool,
}

jw_make :: proc() -> Json_Writer {
	return Json_Writer{b = strings.builder_make()}
}

jw_string_of :: proc(w: ^Json_Writer) -> string {
	return strings.to_string(w.b)
}

@(private = "file")
jw_sep :: proc(w: ^Json_Writer) {
	if w.after_key {
		w.after_key = false
		return
	}
	if len(w.first) == 0 do return
	if w.first[len(w.first) - 1] {
		w.first[len(w.first) - 1] = false
	} else {
		strings.write_byte(&w.b, ',')
	}
}

jw_open :: proc(w: ^Json_Writer) {
	jw_sep(w)
	strings.write_byte(&w.b, '{')
	append(&w.first, true)
}

jw_close :: proc(w: ^Json_Writer) {
	strings.write_byte(&w.b, '}')
	pop(&w.first)
}

jw_open_array :: proc(w: ^Json_Writer) {
	jw_sep(w)
	strings.write_byte(&w.b, '[')
	append(&w.first, true)
}

jw_close_array :: proc(w: ^Json_Writer) {
	strings.write_byte(&w.b, ']')
	pop(&w.first)
}

// jw_key writes a member's key; its value follows without a separator.
jw_key :: proc(w: ^Json_Writer, key: string) {
	jw_sep(w)
	jw_quoted(&w.b, key)
	strings.write_byte(&w.b, ':')
	w.after_key = true
}

jw_str :: proc(w: ^Json_Writer, s: string) {
	jw_value_start(w)
	jw_quoted(&w.b, s)
}

jw_num :: proc(w: ^Json_Writer, v: f64) {
	jw_value_start(w)
	strings.write_string(&w.b, json_float(v))
}

jw_int :: proc(w: ^Json_Writer, v: i64) {
	jw_value_start(w)
	fmt.sbprintf(&w.b, "%d", v)
}

jw_bool :: proc(w: ^Json_Writer, v: bool) {
	jw_value_start(w)
	strings.write_string(&w.b, v ? "true" : "false")
}

jw_null :: proc(w: ^Json_Writer) {
	jw_value_start(w)
	strings.write_string(&w.b, "null")
}

// jw_raw writes JSON text as a value.
jw_raw :: proc(w: ^Json_Writer, raw: string) {
	jw_value_start(w)
	strings.write_string(&w.b, raw)
}

@(private = "file")
jw_value_start :: proc(w: ^Json_Writer) {
	jw_sep(w)
}

// jw_str_html writes s as plain json.Marshal does, with <, > and & escaped: how Go wrote
// optional strings, which the stored bytes keep.
jw_str_html :: proc(w: ^Json_Writer, s: string) {
	jw_value_start(w)
	jw_quoted(&w.b, s, true)
}

// jw_quoted writes s as encoding/json does with SetEscapeHTML(false), or with it when html.
jw_quoted :: proc(b: ^strings.Builder, s: string, html := false) {
	HEX := "0123456789abcdef"
	strings.write_byte(b, '"')
	i := 0
	for i < len(s) {
		c := s[i]
		if c < utf8.RUNE_SELF {
			switch c {
			case '"':
				strings.write_string(b, `\"`)
			case '\\':
				strings.write_string(b, `\\`)
			case '\b':
				strings.write_string(b, `\b`)
			case '\f':
				strings.write_string(b, `\f`)
			case '\n':
				strings.write_string(b, `\n`)
			case '\r':
				strings.write_string(b, `\r`)
			case '\t':
				strings.write_string(b, `\t`)
			case '<', '>', '&':
				if html {
					strings.write_string(b, `\u00`)
					strings.write_byte(b, HEX[c >> 4])
					strings.write_byte(b, HEX[c & 0xf])
				} else {
					strings.write_byte(b, c)
				}
			case:
				if c < 0x20 {
					strings.write_string(b, `\u00`)
					strings.write_byte(b, HEX[c >> 4])
					strings.write_byte(b, HEX[c & 0xf])
				} else {
					strings.write_byte(b, c)
				}
			}
			i += 1
			continue
		}
		r, size := utf8.decode_rune_in_string(s[i:])
		if r == utf8.RUNE_ERROR && size == 1 {
			strings.write_string(b, `�`)
			i += 1
			continue
		}
		if r == 0x2028 || r == 0x2029 {
			strings.write_string(b, r == 0x2028 ? ` ` : ` `)
			i += size
			continue
		}
		strings.write_string(b, s[i:i + size])
		i += size
	}
	strings.write_byte(b, '"')
}
