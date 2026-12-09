package design

import "core:fmt"
import "core:strings"

// A display: list-item element draws a marker before its first line, outside its content box, in
// the text style it has. list-style-type inherits, so Marker_Kind's zero is CSS's initial disc.
Marker_Kind :: enum {
	Disc,
	Circle,
	Square,
	Decimal,
	Decimal_Leading_Zero,
	Lower_Alpha,
	Upper_Alpha,
	Lower_Roman,
	Upper_Roman,
	None,
}

MARKER_NAMES := [Marker_Kind]string {
	.Disc                 = "disc",
	.Circle               = "circle",
	.Square               = "square",
	.Decimal              = "decimal",
	.Decimal_Leading_Zero = "decimal-leading-zero",
	.Lower_Alpha          = "lower-alpha",
	.Upper_Alpha          = "upper-alpha",
	.Lower_Roman          = "lower-roman",
	.Upper_Roman          = "upper-roman",
	.None                 = "none",
}

Marker :: struct {
	kind:       Marker_Kind,
	number:     int,
	typography: Typography,
}

marker_symbol :: proc(kind: Marker_Kind) -> bool {
	return kind == .Disc || kind == .Circle || kind == .Square
}

marker_kind :: proc(name: string) -> (Marker_Kind, bool) {
	switch name {
	case "lower-latin":
		return .Lower_Alpha, true
	case "upper-latin":
		return .Upper_Alpha, true
	}

	for kind_name, kind in MARKER_NAMES {
		if name == kind_name do return kind, true
	}

	return .Disc, false
}

// marker_text is a numbered marker as it reads, with the space after it.
marker_text :: proc(marker: Marker) -> string {
	number := marker.number
	label: string

	#partial switch marker.kind {
	case .Lower_Alpha, .Upper_Alpha:
		label = alphabetic(number)
	case .Lower_Roman, .Upper_Roman:
		label = roman(number)
	case .Decimal_Leading_Zero:
		// Padded to 2 with the minus sign counted, as CSS Counter Styles pads: -2, not -02.
		label = fmt.aprintf("%02d", number)
	}
	if label == "" do label = fmt.aprintf("%d", number)

	if marker.kind == .Upper_Alpha || marker.kind == .Upper_Roman {
		label = strings.to_upper(label)
	}

	return strings.concatenate({label, ".\u00a0"})
}

// alphabetic counts a, b, … z, aa; empty below 1, which reads in digits.
alphabetic :: proc(number: int) -> string {
	letters: [16]u8
	at := len(letters)
	for left := number; left > 0 && at > 0; left = (left - 1) / 26 {
		at -= 1
		letters[at] = 'a' + u8((left - 1) % 26)
	}

	return strings.clone(string(letters[at:]))
}

roman :: proc(number: int) -> string {
	if number < 1 || number > 3999 do return ""

	values := [?]int{1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1}
	numerals := [?]string{"m", "cm", "d", "cd", "c", "xc", "l", "xl", "x", "ix", "v", "iv", "i"}

	builder := strings.builder_make()
	left := number
	for value, i in values {
		for ; left >= value; left -= value {
			strings.write_string(&builder, numerals[i])
		}
	}

	return strings.to_string(builder)
}

// List_Count is where a list's numbering is, as items are read in order.
List_Count :: struct {
	number, step: int,
}

// list_number counts an item among its list's, from the list's start (or, reversed, its
// item count) and each item's value. A hidden item takes the number it would show with, without
// counting.
list_number :: proc(parser: ^Document_Parser, el: ^Html_Node, hidden: bool) -> int {
	list := el.parent
	if list == nil do return 1

	count, found := parser.lists[list]
	if !found {
		_, reversed := html_attr(list, "reversed")
		reversed = reversed && list.data == "ol"
		count.step = -1 if reversed else 1

		if reversed {
			for sibling := list.first_child; sibling != nil; sibling = sibling.next_sibling {
				if sibling.type != .Element do continue

				display := "list-item" if sibling.data == "li" else ""
				for decl in decls_of(parser, sibling) {
					if decl.prop == "display" do display = trim_lower(decl.value)
				}
				if display == "list-item" do count.number += 1
			}
			count.number += 1
		}

		if start, ok := html_attr(list, "start"); ok {
			if first, is_number := css_int(strings.trim_space(start)); is_number {
				count.number = int(first) - count.step
			}
		}
	}

	count.number += count.step
	if value, ok := html_attr(el, "value"); ok {
		if set, is_number := css_int(strings.trim_space(value)); is_number {
			count.number = int(set)
		}
	}
	if !hidden do parser.lists[list] = count

	return count.number
}

// list_marker is a list item's marker; every list item counts, also one without a marker.
list_marker :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	hidden: bool,
) -> ^Marker {
	if style.display != "list-item" do return nil

	number := list_number(parser, el, hidden)
	kind := style.inherit.list_style
	if kind == .None do return nil

	marker := new(Marker)
	marker.kind = kind
	marker.number = number
	marker.typography = marker_typography(kind, inherited_typography(style.inherit))

	return marker
}

// marker_typography is the item's text style without what a marker does not take.
marker_typography :: proc(kind: Marker_Kind, item: Typography) -> Typography {
	typography := item
	typography.decoration = {}
	typography.text_align = {}
	if !marker_symbol(kind) {
		features, ok := features_with_numeric(typography.font_features, "tabular-nums")
		if ok do typography.font_features = features
	}

	return typography
}

// list_type is the list-style-type an ol or li type attribute asks for.
list_type :: proc(type: string) -> (string, bool) {
	switch type {
	case "1":
		return "decimal", true
	case "a":
		return "lower-alpha", true
	case "A":
		return "upper-alpha", true
	case "i":
		return "lower-roman", true
	case "I":
		return "upper-roman", true
	case "disc", "circle", "square":
		return type, true
	}

	return "", false
}
