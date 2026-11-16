package designobo

import "core:strconv"
import "core:strings"

// Frame documents as a JSON tree that keeps key order and number text, so a document that is
// read and written back unchanged is byte for byte what it was. Edits work on this tree.

Json :: union {
	Json_Null,
	bool,
	Json_Number,
	string,
	^Json_Array,
	^Json_Object,
}

Json_Null :: struct {}
Json_Number :: distinct string // as written

Json_Array :: struct {
	items: [dynamic]Json,
}

Json_Object :: struct {
	keys: [dynamic]string,
	vals: [dynamic]Json,
}

Json_Parser :: struct {
	s:   string,
	i:   int,
	err: bool,
}

json_parse :: proc(s: string, allocator := context.allocator) -> (Json, bool) {
	context.allocator = allocator
	p := Json_Parser{s = s}
	v := json_value(&p)
	json_space(&p)
	return v, !p.err && p.i == len(s)
}

@(private = "file")
json_space :: proc(p: ^Json_Parser) {
	for p.i < len(p.s) && (p.s[p.i] == ' ' || p.s[p.i] == '\n' || p.s[p.i] == '\t' || p.s[p.i] == '\r') do p.i += 1
}

@(private = "file")
json_value :: proc(p: ^Json_Parser) -> Json {
	json_space(p)
	if p.i >= len(p.s) {
		p.err = true
		return nil
	}
	switch p.s[p.i] {
	case '{':
		p.i += 1
		o := new(Json_Object)
		json_space(p)
		if p.i < len(p.s) && p.s[p.i] == '}' {
			p.i += 1
			return o
		}
		for !p.err {
			json_space(p)
			k, ok := json_string(p)
			if !ok do break
			json_space(p)
			if p.i >= len(p.s) || p.s[p.i] != ':' {
				p.err = true
				break
			}
			p.i += 1
			append(&o.keys, k)
			append(&o.vals, json_value(p))
			json_space(p)
			if p.i < len(p.s) && p.s[p.i] == ',' {
				p.i += 1
				continue
			}
			if p.i < len(p.s) && p.s[p.i] == '}' {
				p.i += 1
				break
			}
			p.err = true
		}
		return o
	case '[':
		p.i += 1
		a := new(Json_Array)
		json_space(p)
		if p.i < len(p.s) && p.s[p.i] == ']' {
			p.i += 1
			return a
		}
		for !p.err {
			append(&a.items, json_value(p))
			json_space(p)
			if p.i < len(p.s) && p.s[p.i] == ',' {
				p.i += 1
				continue
			}
			if p.i < len(p.s) && p.s[p.i] == ']' {
				p.i += 1
				break
			}
			p.err = true
		}
		return a
	case '"':
		s, _ := json_string(p)
		return s
	case 't':
		return json_word(p, "true", true)
	case 'f':
		return json_word(p, "false", false)
	case 'n':
		json_word(p, "null", false)
		return Json_Null{}
	}
	start := p.i
	for p.i < len(p.s) && strings.index_byte("-+.eE0123456789", p.s[p.i]) >= 0 do p.i += 1
	if p.i == start {
		p.err = true
		return nil
	}
	return Json_Number(strings.clone(p.s[start:p.i]))
}

@(private = "file")
json_word :: proc(p: ^Json_Parser, w: string, v: bool) -> bool {
	if !strings.has_prefix(p.s[p.i:], w) {
		p.err = true
		return false
	}
	p.i += len(w)
	return v
}

@(private = "file")
json_string :: proc(p: ^Json_Parser) -> (string, bool) {
	if p.i >= len(p.s) || p.s[p.i] != '"' {
		p.err = true
		return "", false
	}
	start := p.i
	p.i += 1
	escaped := false
	for p.i < len(p.s) && p.s[p.i] != '"' {
		if p.s[p.i] == '\\' {
			escaped = true
			p.i += 1
		}
		p.i += 1
	}
	if p.i >= len(p.s) {
		p.err = true
		return "", false
	}
	p.i += 1
	raw := p.s[start:p.i]
	if !escaped do return strings.clone(raw[1:len(raw) - 1]), true
	s, _, ok := strconv.unquote_string(raw)
	if !ok {
		p.err = true
		return "", false
	}
	return strings.clone(s), true
}

json_write :: proc(b: ^strings.Builder, v: Json) {
	switch x in v {
	case Json_Null:
		strings.write_string(b, "null")
	case bool:
		strings.write_string(b, x ? "true" : "false")
	case Json_Number:
		strings.write_string(b, string(x))
	case string:
		json_quote(b, x)
	case ^Json_Array:
		strings.write_byte(b, '[')
		for item, i in x.items {
			if i > 0 do strings.write_byte(b, ',')
			json_write(b, item)
		}
		strings.write_byte(b, ']')
	case ^Json_Object:
		strings.write_byte(b, '{')
		for k, i in x.keys {
			if i > 0 do strings.write_byte(b, ',')
			json_quote(b, k)
			strings.write_byte(b, ':')
			json_write(b, x.vals[i])
		}
		strings.write_byte(b, '}')
	case:
		strings.write_string(b, "null")
	}
}

json_string_of :: proc(v: Json, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	json_write(&b, v)
	return strings.to_string(b)
}

json_quote :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				hex := "0123456789abcdef"
				strings.write_string(b, `\u00`)
				strings.write_byte(b, hex[ch >> 4])
				strings.write_byte(b, hex[ch & 15])
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

json_get :: proc(o: ^Json_Object, key: string) -> (Json, bool) {
	if o == nil do return nil, false
	for k, i in o.keys {
		if k == key do return o.vals[i], true
	}
	return nil, false
}

json_set :: proc(o: ^Json_Object, key: string, v: Json) {
	for k, i in o.keys {
		if k == key {
			o.vals[i] = v
			return
		}
	}
	append(&o.keys, strings.clone(key))
	append(&o.vals, v)
}

json_remove :: proc(o: ^Json_Object, key: string) {
	for k, i in o.keys {
		if k == key {
			ordered_remove(&o.keys, i)
			ordered_remove(&o.vals, i)
			return
		}
	}
}

json_str :: proc(o: ^Json_Object, key: string) -> string {
	v, _ := json_get(o, key)
	s, _ := v.(string)
	return s
}

// A number field; ok is false for a missing key or one holding another kind ("fill", "hug").
json_num :: proc(o: ^Json_Object, key: string) -> (f64, bool) {
	v, _ := json_get(o, key)
	n, is := v.(Json_Number)
	if !is do return 0, false
	return strconv.parse_f64(string(n))
}

json_number :: proc(v: f64) -> Json_Number {
	r := f64(i64(v))
	if r == v do return Json_Number(strings.clone(strconv.write_int(make([]u8, 24, context.temp_allocator), i64(v), 10)))
	buf: [64]u8
	s := strconv.write_float(buf[:], v, 'f', 2, 64)
	s = strings.trim_right(s, "0")
	s = strings.trim_right(s, ".")
	if len(s) > 0 && s[0] == '+' do s = s[1:]
	return Json_Number(strings.clone(s))
}

json_children :: proc(o: ^Json_Object) -> ^Json_Array {
	v, _ := json_get(o, "children")
	a, _ := v.(^Json_Array)
	return a
}

// The node with id under root, its parent and its index there.
json_find :: proc(root: ^Json_Object, id: string) -> (node, parent: ^Json_Object, index: int) {
	if json_str(root, "id") == id do return root, nil, -1
	kids := json_children(root)
	if kids == nil do return nil, nil, -1
	for item, i in kids.items {
		o, _ := item.(^Json_Object)
		if o == nil do continue
		if json_str(o, "id") == id do return o, root, i
		if n, p, k := json_find(o, id); n != nil do return n, p, k
	}
	return nil, nil, -1
}

json_clone :: proc(v: Json) -> Json {
	switch x in v {
	case Json_Null, bool:
		return x
	case Json_Number:
		return Json_Number(strings.clone(string(x)))
	case string:
		return strings.clone(x)
	case ^Json_Array:
		a := new(Json_Array)
		for item in x.items do append(&a.items, json_clone(item))
		return a
	case ^Json_Object:
		o := new(Json_Object)
		for k, i in x.keys {
			append(&o.keys, strings.clone(k))
			append(&o.vals, json_clone(x.vals[i]))
		}
		return o
	}
	return nil
}
