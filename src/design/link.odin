package design

import "core:strings"

// A link is an <a href> around a run of a text, and Span.link holds its address. How it looks is
// the run's own style, as for any text: link_span gives the one links made here have.

// As readable on white as on the default dark canvas, like the ink of notes (HAND_NOTE_INK).
@(rodata)
LINK_COLOR := Color{0x40, 0x78, 0xe8, 255}

@(rodata)
LINK_CSS := "color: #4078e8; text-decoration: underline"

MAX_LINK_BYTES :: 2048

// link_href is the address of el when it's a link.
link_href :: proc(el: ^Html_Node) -> (string, bool) {
	if el.data != "a" do return "", false

	written, _ := html_attr(el, "href")
	href := strings.trim_space(written)
	if href == "" || len(href) > MAX_LINK_BYTES do return "", false

	return href, true
}

@(private = "file")
link_decoration :: proc() -> Decoration {
	return {lines = {.Underline}}
}

// link_span is span as a link to link, or with "" as text again, without the look of one.
link_span :: proc(span: Span, link: string) -> Span {
	linked := span
	linked.link = link
	if link != "" {
		linked.color = LINK_COLOR
		linked.decoration = link_decoration()
		return linked
	}

	if linked.color == LINK_COLOR do linked.color = nil
	if linked.decoration == link_decoration() do linked.decoration = nil

	return linked
}

// text_link is where the run of text at span_index goes, "" when it's no link. A text drawn
// without spans has one run.
text_link :: proc(text: ^Text, span_index: int) -> string {
	link := ""
	if span_index < len(text.spans) {
		link = text.spans[span_index].link
	} else if text.folded != nil {
		link = text.folded.span.link
	}
	if link == "" do link = text.link

	return link
}
