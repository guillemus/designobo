package look

import "app:theme"

Surface :: enum u8 {
	None,
	Card,
	Popover,
	Dialog,
	Well,
	Panel,
	Toast,
	Tip,
	Input,
}

Surface_Style :: struct {
	fill, line: Color,
	radius:     f32,
	shadow:     theme.Shadow,
}

surface_style :: proc(surface: Surface) -> Surface_Style {
	switch surface {
	case .None:
	case .Card:
		return {theme.CANVAS, theme.LINE, theme.RADIUS_XL, theme.SHADOW_CARD}
	case .Popover:
		return {theme.SURFACE_RAISED, theme.LINE, theme.RADIUS_LG, theme.SHADOW_POPOVER}
	case .Dialog:
		return {theme.SURFACE_RAISED, theme.LINE, theme.RADIUS_LG, theme.SHADOW_DIALOG}
	case .Well:
		return {theme.SURFACE, theme.LINE, theme.RADIUS_LG, {}}
	case .Panel:
		return {theme.CANVAS, {}, 0, {}}
	case .Toast:
		return {theme.SURFACE_RAISED, theme.LINE, 9, theme.SHADOW_TOAST}
	case .Tip:
		return {theme.BACKDROP, {}, theme.RADIUS_MD, theme.SHADOW_TIP}
	case .Input:
		return {theme.SURFACE, theme.LINE, theme.RADIUS_MD, {}}
	}
	return {}
}
