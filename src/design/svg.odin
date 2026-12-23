#+feature dynamic-literals
package design

import "core:strings"

// The renderer rasterises svg markup with resvg, as a standalone document. This allowed list is
// what it draws the way a browser does; everything else is dropped here so markup never depends
// on features that would render differently (or not at all) on the canvas.
SVG_ELEMENTS := map[string]bool {
	"svg"            = true,
	"g"              = true,
	"defs"           = true,
	"path"           = true,
	"rect"           = true,
	"circle"         = true,
	"ellipse"        = true,
	"line"           = true,
	"polyline"       = true,
	"polygon"        = true,
	"linearGradient" = true,
	"radialGradient" = true,
	"stop"           = true,
	"clipPath"       = true,
	"mask"           = true,
	"use"            = true,
	"symbol"         = true,
	"marker"         = true,
	"pattern"        = true,
	"text"           = true,
	"tspan"          = true,
}

// Dropped without a warning: they draw nothing.
SVG_SILENT := map[string]bool {
	"script"   = true,
	"title"    = true,
	"desc"     = true,
	"metadata" = true,
}

SVG_ATTRS := map[string]bool {
	"id"                  = true,
	"href"                = true,
	"transform"           = true,
	"viewBox"             = true,
	"preserveAspectRatio" = true,
	"d"                   = true,
	"x"                   = true,
	"y"                   = true,
	"width"               = true,
	"height"              = true,
	"rx"                  = true,
	"ry"                  = true,
	"cx"                  = true,
	"cy"                  = true,
	"r"                   = true,
	"fx"                  = true,
	"fy"                  = true,
	"fr"                  = true,
	"x1"                  = true,
	"y1"                  = true,
	"x2"                  = true,
	"y2"                  = true,
	"points"              = true,
	"pathLength"          = true,
	"offset"              = true,
	"gradientUnits"       = true,
	"gradientTransform"   = true,
	"spreadMethod"        = true,
	"clipPathUnits"       = true,
	"maskUnits"           = true,
	"maskContentUnits"    = true,
	"patternUnits"        = true,
	"patternContentUnits" = true,
	"patternTransform"    = true,
	"markerWidth"         = true,
	"markerHeight"        = true,
	"refX"                = true,
	"refY"                = true,
	"orient"              = true,
	"markerUnits"         = true,
	"dx"                  = true,
	"dy"                  = true,
}

// SVG presentation properties, as attributes or in a child's style="".
SVG_PRESENTATION := map[string]bool {
	"fill"              = true,
	"fill-opacity"      = true,
	"fill-rule"         = true,
	"stroke"            = true,
	"stroke-width"      = true,
	"stroke-linecap"    = true,
	"stroke-linejoin"   = true,
	"stroke-miterlimit" = true,
	"stroke-dasharray"  = true,
	"stroke-dashoffset" = true,
	"stroke-opacity"    = true,
	"opacity"           = true,
	"stop-color"        = true,
	"stop-opacity"      = true,
	"color"             = true,
	"display"           = true,
	"visibility"        = true,
	"clip-path"         = true,
	"clip-rule"         = true,
	"mask"              = true,
	"mask-type"         = true,
	"marker-start"      = true,
	"marker-mid"        = true,
	"marker-end"        = true,
	"paint-order"       = true,
	"shape-rendering"   = true,
	"mix-blend-mode"    = true,
	"isolation"         = true,
	"font-family"       = true,
	"font-size"         = true,
	"font-weight"       = true,
	"font-style"        = true,
	"letter-spacing"    = true,
	"text-anchor"       = true,
	"dominant-baseline" = true,
}

SVG_COLOR_PROPS := map[string]bool {
	"fill"       = true,
	"stroke"     = true,
	"stop-color" = true,
	"color"      = true,
}

SVG_REF_PROPS := map[string]bool {
	"clip-path"    = true,
	"mask"         = true,
	"marker-start" = true,
	"marker-mid"   = true,
	"marker-end"   = true,
}

// SVG_PAINT_PROPS on the svg element itself are SVG presentation properties, kept as attributes.
SVG_PAINT_PROPS := map[string]bool {
	"fill"            = true,
	"stroke"          = true,
	"stroke-width"    = true,
	"stroke-linecap"  = true,
	"stroke-linejoin" = true,
}

@(private = "file")
Svg_Copy :: struct {
	scope:   Scope,
	inherit: Inherited,
	warned:  map[string]bool,
}

@(private = "file")
svg_warn :: proc(svg_copy: ^Svg_Copy, tag, problem, suggestion: string) {
	if svg_copy.warned[tag] do return

	svg_copy.warned[tag] = true
	warn(svg_copy.scope, "", "", problem, suggestion)
}

// svg_markup renders the svg standalone at its node size: only the allowed elements and
// attributes, styles as attributes, var() from the theme, colours as hex, and the svg's own paint
// properties on the root.
svg_markup :: proc(
	svg_element: ^Html_Node,
	decls: []Decl,
	width, height: f64,
	inherit: Inherited,
	scope: Scope,
) -> (
	string,
	string,
) {
	svg_copy := Svg_Copy {
		scope   = scope,
		inherit = inherit,
	}

	root := new(Html_Node)
	root.type = .Element
	root.data = "svg"
	root.namespace = svg_element.namespace
	xmlns_attr := Html_Attr {
		key   = "xmlns",
		value = "http://www.w3.org/2000/svg",
	}
	append(&root.attrs, xmlns_attr)

	for attr in svg_element.attrs {
		is_root_attr :=
			attr.key == "viewBox" ||
			attr.key == "preserveAspectRatio" ||
			SVG_PRESENTATION[attr.key]
		if attr.namespace == "" && is_root_attr && attr.key != "color" {
			set_svg_attr(&svg_copy, &root.attrs, attr.key, attr.value)
		}
	}

	for decl in decls {
		if SVG_PAINT_PROPS[decl.prop] {
			set_svg_attr(&svg_copy, &root.attrs, decl.prop, decl.value)
		}
	}

	set_attr(&root.attrs, "width", css_format_number(width))
	set_attr(&root.attrs, "height", css_format_number(height))

	if drawn, ok := svg_drawn(svg_element.svg_inner); ok {
		markup_builder := strings.builder_make()
		if err := html_render(&markup_builder, root); err != "" {
			return "", strings.concatenate({"render svg: ", err})
		}

		opened := strings.trim_suffix(strings.to_string(markup_builder), "</svg>")
		return svg_checked(strings.concatenate({opened, drawn, "</svg>"}))
	}

	copy_children(&svg_copy, svg_element, root)

	labels := svg_labels(root)
	if len(labels) > 0 {
		// Text inherits the page's font like in a browser, as the standalone markup has no page.
		typo := inherit.typo
		inherited := [?][2]string {
			{"font-family", typo.font_family},
			{"font-size", css_format_number(typo.font_size)},
			{"font-weight", css_format_number(f64(typo.font_weight))},
			{"font-style", "italic" if typo.italic else "normal"},
		}
		for pair in inherited {
			if _, ok := html_attr(root, pair[0]); !ok && pair[1] != "" {
				set_attr(&root.attrs, pair[0], pair[1])
			}
		}

		for label in labels {
			if label.skewed {
				warn(
					scope,
					"",
					"",
					"svg text is drawn without rotation or skew",
					"rotate the whole svg with a CSS transform",
				)
				break
			}
		}
	}

	markup_builder := strings.builder_make()
	if err := html_render(&markup_builder, root); err != "" {
		return "", strings.concatenate({"render svg: ", err})
	}

	markup := strings.to_string(markup_builder)
	// The text of labels takes its font from around the svg.
	if svg_element.svg_inner != "" && len(labels) == 0 {
		// No attribute holds a bare >, which is written escaped.
		inner_start := strings.index_byte(markup, '>') + 1
		drawn := strings.trim_suffix(markup[inner_start:], "</svg>")
		svg_drawn_keep(svg_element.svg_inner, drawn)
	}

	return svg_checked(markup)
}

@(private = "file")
svg_checked :: proc(markup: string) -> (string, string) {
	if len(markup) > MAX_SVG_BYTES {
		return "", limit_error(
			"an svg is %d KiB, over the limit of %d KiB; simplify its paths or use an img",
			len(markup) >> 10,
			MAX_SVG_BYTES >> 10,
		)
	}

	return markup, ""
}

@(private = "file")
copy_children :: proc(svg_copy: ^Svg_Copy, src, dst: ^Html_Node) {
	for child := src.first_child; child != nil; child = child.next_sibling {
		is_text := src.data == "text" || src.data == "tspan"
		if child.type == .Text && is_text {
			text := new(Html_Node)
			text.type = .Text
			text.data = child.data
			html_append_child(dst, text)
			continue
		}

		switch {
		case child.type != .Element || SVG_SILENT[child.data]:
			continue
		case !SVG_ELEMENTS[child.data]:
			warn_svg_element(svg_copy, child.data)
			continue
		}

		clone := new(Html_Node)
		clone.type = child.type
		clone.data = child.data
		clone.namespace = child.namespace

		for child_attr in child.attrs {
			attr := child_attr
			key := attr.key

			if attr.namespace == "xlink" && key == "href" {
				attr.namespace = ""
			}

			is_known_attr := SVG_ATTRS[key] || SVG_PRESENTATION[key]
			if attr.namespace != "" || !is_known_attr {
				continue
			}

			if key == "href" {
				href := strings.trim_space(attr.value)
				if !strings.has_prefix(href, "#") do continue
			}

			set_svg_attr(svg_copy, &clone.attrs, key, attr.value)
		}

		// Like CSS, style="" wins over the presentation attributes.
		if style, ok := html_attr(child, "style"); ok {
			for decl in parse_style_attr(style) {
				if SVG_PRESENTATION[decl.prop] {
					set_svg_attr(svg_copy, &clone.attrs, decl.prop, decl.value)
				}
			}
		}

		html_append_child(dst, clone)
		copy_children(svg_copy, child, clone)
	}
}

@(private = "file")
warn_svg_element :: proc(svg_copy: ^Svg_Copy, tag: string) {
	switch {
	case tag == "style":
		svg_warn(
			svg_copy,
			tag,
			"<style> is not supported inside an svg",
			"set fill, stroke and the other properties as attributes",
		)

	case tag == "textPath":
		svg_warn(
			svg_copy,
			tag,
			"<textPath> is not supported inside an svg",
			"place the text with x and y on a <text>",
		)

	case tag == "image":
		svg_warn(
			svg_copy,
			tag,
			"<image> is not supported inside an svg",
			"use an <img> next to the svg",
		)
	case tag == "foreignObject":
		svg_warn(
			svg_copy,
			tag,
			"<foreignObject> is not supported inside an svg",
			"draw it with svg shapes",
		)
	case tag == "filter" || strings.has_prefix(tag, "fe"):
		svg_warn(
			svg_copy,
			"filter",
			"svg filters are not supported",
			"draw the effect with shapes, gradients and opacity",
		)

	case:
		problem := strings.concatenate({"<", tag, "> is not supported inside an svg"})
		svg_warn(
			svg_copy,
			tag,
			problem,
			"use paths, basic shapes, groups, gradients, patterns, clipPath, mask and use",
		)
	}
}

set_attr :: proc(attrs: ^[dynamic]Html_Attr, key, value: string) {
	for &attr in attrs {
		if attr.namespace == "" && attr.key == key {
			attr.value = value
			return
		}
	}

	new_attr := Html_Attr {
		key   = key,
		value = value,
	}
	append(attrs, new_attr)
}

// set_svg_attr sets a normalised attribute, or leaves it out when its value is not one the
// renderer reads the way a browser does.
@(private = "file")
set_svg_attr :: proc(svg_copy: ^Svg_Copy, attrs: ^[dynamic]Html_Attr, key, value: string) {
	value := strings.trim_space(value)
	if strings.contains(value, "var(") {
		resolved, ok := resolve_decl_vars({key, value}, svg_copy.inherit, svg_copy.scope)
		if !ok do return

		value = strings.trim_space(resolved)
	}

	if SVG_COLOR_PROPS[key] {
		allows_url := key == "fill" || key == "stroke"
		paint, ok := svg_paint(value, allows_url)
		if !ok do return

		value = paint
	}

	if SVG_REF_PROPS[key] && value != "none" && !local_url(value) {
		return
	}

	set_attr(attrs, key, value)
}

// svg_paint normalises a colour to hex, which every svg renderer reads the same way.
svg_paint :: proc(value: string, allow_url: bool) -> (string, bool) {
	lower_value := lower(value)
	switch {
	case lower_value == "none":
		return "none", true
	case lower_value == "currentcolor":
		return "currentColor", true

	case allow_url && strings.has_prefix(lower_value, "url("):
		close_paren := strings.index_byte(value, ')')
		if close_paren < 0 || !local_url(value[:close_paren + 1]) {
			return "", false
		}

		ref := value[:close_paren + 1]
		rest := strings.trim_space(value[close_paren + 1:])
		if rest == "" do return ref, true

		fallback, ok := svg_paint(rest, false)
		if !ok do return ref, true

		return strings.concatenate({ref, " ", fallback}), true
	}

	color, ok := parse_color(value)
	if !ok do return "", false

	return color_hex(color), true
}

local_url :: proc(value: string) -> bool {
	inner := cut_prefix(value, "url(") or_return

	inner = strings.trim_space(inner)
	inner = strings.trim_suffix(inner, ")")
	inner = strings.trim(inner, ` "'`)
	return strings.has_prefix(inner, "#")
}
