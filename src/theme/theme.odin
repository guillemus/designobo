package theme

import "app:render"

Color :: render.Color

FONT :: "Funnel Display"
LOGO_SVG :: #load("../../assets/logo.svg", string)

WEIGHT_REGULAR :: 400
WEIGHT_MEDIUM :: 500
WEIGHT_SEMIBOLD :: 600
WEIGHT_HEADING :: 650
WEIGHT_BOLD :: 700

TEXT_LABEL :: f32(12)
TEXT_UI :: f32(14)
TEXT_HEADING :: f32(28)

BLACK :: Color{0x00, 0x00, 0x00, 255}
WHITE :: Color{0xff, 0xff, 0xff, 255}

BACKDROP :: Color{0x10, 0x12, 0x15, 255}
CANVAS :: Color{0x19, 0x1a, 0x1d, 255}
SURFACE :: Color{0x22, 0x25, 0x2a, 255}
SURFACE_RAISED :: Color{0x29, 0x2d, 0x33, 255}
SURFACE_PRESSED :: Color{0x33, 0x37, 0x3d, 255}
SELECTED :: Color{0x3d, 0x41, 0x48, 255}
HUD :: Color{0x11, 0x12, 0x14, 255}
CHECKER :: Color{0xe5, 0xe7, 0xeb, 255}

FILL :: Color{255, 255, 255, 15}
FILL_STRONG :: Color{255, 255, 255, 26}

LINE_SUBTLE :: Color{0x2b, 0x2e, 0x33, 255}
LINE :: Color{0x36, 0x3a, 0x42, 255}
LINE_STRONG :: Color{0x4a, 0x4f, 0x59, 255}

INK :: Color{0xf4, 0xf5, 0xf7, 255}
INK_SECONDARY :: Color{0xb9, 0xbe, 0xc8, 255}
MUTED :: Color{0x85, 0x8b, 0x96, 255}
FAINT :: Color{0x5f, 0x65, 0x6f, 255}

ACCENT :: Color{0x0d, 0x99, 0xff, 255}
ACCENT_HOVER :: Color{0x35, 0xa9, 0xff, 255}
ACCENT_SOFT :: Color{0x0d, 0x99, 0xff, 46}
BRAND :: Color{0xf2, 0x7c, 0x5a, 255}
COMPONENT :: Color{0xc4, 0xa3, 0xff, 255}
CHIP_INK :: Color{0x96, 0xca, 0xff, 255}

AGENT_CLAUDE :: Color{0xd9, 0x77, 0x57, 255}
AGENT_YELLOW :: Color{0xf2, 0xc9, 0x4c, 255}
AGENT_PINK :: Color{0xef, 0x6f, 0x9c, 255}
AVATAR_GREEN :: Color{0x17, 0xa6, 0x73, 255}
PRESENCE_RED :: Color{0xe5, 0x48, 0x4d, 255}

DANGER :: Color{0xf3, 0x9a, 0x8b, 255}
DANGER_FILL :: Color{0xe7, 0x00, 0x0b, 255}
DANGER_FILL_HOVER :: Color{0xfb, 0x2c, 0x36, 255}
SUCCESS :: Color{0x00, 0xd4, 0x92, 255}
WARNING :: Color{0xff, 0xd2, 0x30, 255}

LOGO_BG :: BLACK
LOGO_INK :: WHITE

Type :: struct {
	size, line_height: f32,
}

TYPE_BODY :: Type{14, 21}
TYPE_META :: Type{11, 16}
TYPE_LABEL :: Type{12, 18}
TYPE_COMPACT :: Type{13, 20}
TYPE_EMPHASIS :: Type{16, 24}
TYPE_TITLE :: Type{22, 28}
TYPE_HEADING :: Type{28, 34}
TYPE_DISPLAY :: Type{60, 60}

RADIUS_SM :: f32(4)
RADIUS_MD :: f32(6)
RADIUS_LG :: f32(8)
RADIUS_XL :: f32(12)

Shadow :: struct {
	offset: [2]f32,
	blur:   f32,
	color:  Color,
}

SHADOW_POPOVER :: Shadow{{0, 12}, 32, {0, 0, 0, 77}}
SHADOW_DIALOG :: Shadow{{0, 12}, 40, {0, 0, 0, 90}}
SHADOW_CARD :: Shadow{{0, 12}, 32, {0, 0, 0, 70}}
SHADOW_TOAST :: Shadow{{0, 8}, 20, {0, 0, 0, 90}}
SHADOW_TIP :: Shadow{{0, 4}, 12, {0, 0, 0, 90}}
SHADOW_LIFT :: Shadow{{0, 8}, 20, {0, 0, 0, 70}}
