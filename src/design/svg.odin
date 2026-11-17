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
	sc:     Scope,
	warned: map[string]bool,
}

@(private = "file")
svg_warn :: proc(c: ^Svg_Copy, tag, problem, suggestion: string) {
	if c.warned[tag] do return
	c.warned[tag] = true
	warn(c.sc, "", "", problem, suggestion)
}

// svg_markup renders the svg standalone at its node size: only the allowed elements and
// attributes, styles as attributes, colours as hex, and the svg's own paint properties on the root.
svg_markup :: proc(el: ^Html_Node, decls: []Decl, w, h: f64, sc: Scope) -> (string, string) {
	root := new(Html_Node)
	root.type, root.data, root.namespace = .Element, "svg", el.namespace
	append(&root.attrs, Html_Attr{key = "xmlns", val = "http://www.w3.org/2000/svg"})

	for a in el.attrs {
		if a.namespace == "" &&
		   (a.key == "viewBox" || a.key == "preserveAspectRatio" || SVG_PRESENTATION[a.key]) &&
		   a.key != "color" {
			set_svg_attr(&root.attrs, a.key, a.val)
		}
	}

	for d in decls do if SVG_PAINT_PROPS[d.prop] do set_svg_attr(&root.attrs, d.prop, d.value)
	set_attr(&root.attrs, "width", css_format_number(w))
	set_attr(&root.attrs, "height", css_format_number(h))

	c := Svg_Copy {
		sc = sc,
	}
	copy_children(&c, el, root)

	s := strings.builder_make()
	if err := html_render(&s, root); err != "" do return "", strings.concatenate({"render svg: ", err})

	if strings.builder_len(s) > MAX_SVG_BYTES {
		return "", err_limit(
			"an svg is %d KiB, over the limit of %d KiB; simplify its paths or use an img",
			strings.builder_len(s) >> 10,
			MAX_SVG_BYTES >> 10,
		)
	}

	return strings.to_string(s), ""
}

@(private = "file")
copy_children :: proc(c: ^Svg_Copy, src, dst: ^Html_Node) {
	for child := src.first_child; child != nil; child = child.next_sibling {
		switch {
		case child.type != .Element || SVG_SILENT[child.data]:
			continue
		case !SVG_ELEMENTS[child.data]:
			warn_svg_element(c, child.data)
			continue
		}

		clone := new(Html_Node)
		clone.type, clone.data, clone.namespace = child.type, child.data, child.namespace

		for a in child.attrs {
			a := a
			key := a.key

			if a.namespace == "xlink" && key == "href" do a.namespace = ""
			if a.namespace != "" || !SVG_ATTRS[key] && !SVG_PRESENTATION[key] do continue
			if key == "href" && !strings.has_prefix(strings.trim_space(a.val), "#") do continue
			set_svg_attr(&clone.attrs, key, a.val)
		}

		// Like CSS, style="" wins over the presentation attributes.
		if style, ok := html_attr(child, "style"); ok {
			for d in parse_style_attr(style) do if SVG_PRESENTATION[d.prop] do set_svg_attr(&clone.attrs, d.prop, d.value)
		}

		html_append_child(dst, clone)
		copy_children(c, child, clone)
	}
}

@(private = "file")
warn_svg_element :: proc(c: ^Svg_Copy, tag: string) {
	switch {
	case tag == "style":
		svg_warn(
			c,
			tag,
			"<style> is not supported inside an svg",
			"set fill, stroke and the other properties as attributes",
		)

	case tag == "text" || tag == "tspan" || tag == "textPath":
		svg_warn(
			c,
			"text",
			"<text> is not supported inside an svg",
			"put the text next to the svg as an HTML text element",
		)

	case tag == "image":
		svg_warn(c, tag, "<image> is not supported inside an svg", "use an <img> next to the svg")
	case tag == "foreignObject":
		svg_warn(c, tag, "<foreignObject> is not supported inside an svg", "draw it with svg shapes")
	case tag == "filter" || strings.has_prefix(tag, "fe"):
		svg_warn(c, "filter", "svg filters are not supported", "draw the effect with shapes, gradients and opacity")

	case:
		svg_warn(
			c,
			tag,
			strings.concatenate({"<", tag, "> is not supported inside an svg"}),
			"use paths, basic shapes, groups, gradients, patterns, clipPath, mask and use",
		)
	}
}

set_attr :: proc(attrs: ^[dynamic]Html_Attr, key, value: string) {
	for &a in attrs {
		if a.namespace == "" && a.key == key {
			a.val = value
			return
		}
	}

	append(attrs, Html_Attr{key = key, val = value})
}

// set_svg_attr sets a normalised attribute, or leaves it out when its value is not one the
// renderer reads the way a browser does.
set_svg_attr :: proc(attrs: ^[dynamic]Html_Attr, key, value: string) {
	value := strings.trim_space(value)
	if strings.contains(lower(value), "var(") do return

	if SVG_COLOR_PROPS[key] {
		v, ok := svg_paint(value, key == "fill" || key == "stroke")
		if !ok do return
		value = v
	}

	if SVG_REF_PROPS[key] && value != "none" && !local_url(value) do return
	set_attr(attrs, key, value)
}

// svg_paint normalises a colour to hex, which every svg renderer reads the same way.
svg_paint :: proc(value: string, url: bool) -> (string, bool) {
	l := lower(value)
	switch {
	case l == "none":
		return "none", true
	case l == "currentcolor":
		return "currentColor", true

	case url && strings.has_prefix(l, "url("):
		end := strings.index_byte(value, ')')
		if end < 0 || !local_url(value[:end + 1]) do return "", false

		ref := value[:end + 1]
		rest := strings.trim_space(value[end + 1:])

		if rest == "" do return ref, true
		fallback, ok := svg_paint(rest, false)
		if !ok do return ref, true
		return strings.concatenate({ref, " ", fallback}), true
	}

	c, ok := parse_color(value)
	if !ok do return "", false
	return color_hex(c), true
}

local_url :: proc(value: string) -> bool {
	inner, ok := cut_prefix(value, "url(")
	if !ok do return false
	inner = strings.trim(strings.trim_suffix(strings.trim_space(inner), ")"), ` "'`)
	return strings.has_prefix(inner, "#")
}
