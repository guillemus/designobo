#+feature dynamic-literals
package instances

import "app:design"
import "app:render"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// An instance draws as its component's HTML written in its place: every property an instance's
// style takes is drawn on an instance, on the same div and on the instance once detached, by the
// app's renderer. tests/css compares divs with Chrome, so what holds for them holds for instances.

FRAME_W :: 320
FRAME_H :: 240
COMPONENT_FILE :: 70
SIBLING_FILE :: 71

// A pixel differs when a channel is further apart than this.
TOLERANCE :: 8

FONTS :: [4][]u8 {
	#load("../../assets/fonts/InterVariable.ttf"),
	#load("../../assets/fonts/InterVariable-Italic.ttf"),
	#load("../../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../../assets/fonts/FunnelDisplay-Variable.ttf"),
}

ROW :: "display: flex; flex-direction: row"
COLUMN :: "display: flex; flex-direction: column"
BLOCK :: "display: block"
GRID :: "display: grid; grid-template-columns: 1fr 1fr; grid-template-rows: 40px 40px"

SIZED :: "width: 60px; height: 40px"
WIDE :: "width: 100px; height: 40px"
TALL :: "width: 60px; height: 70px"
FITS :: "width: fit-content; height: fit-content"

DOT :: `<div style="width: 20px; height: 10px; background: #ef4444"></div>`
DOTS :: DOT + DOT + DOT
LONG :: `<div style="flex-shrink: 0; width: 130px; height: 80px; background: #ef4444"></div>`
MARK :: `<div style="width: 10px; height: 20px; background: #facc15"></div>`
WORDS :: `<p>Some words that wrap here</p>`
TURNED :: `<div style="width: 30px; height: 30px; background: #ef4444; transform: rotateY(50deg)"></div>`
UNDER :: `<div style="position: absolute; z-index: -1; left: -10px; top: 5px; width: 50px; height: 20px; background: #ef4444"></div>`
PIECE :: `<div style="display: inline-block; width: 20px; height: 10px; background: #ef4444"></div>`
PIECES :: "\n\t" + PIECE + "\n\t" + PIECE + "\n"
TABLE :: "display: table; border-spacing: 4px"
CELL :: `<div style="display: table-cell; background: #facc15">Cell</div>`
CELLS :: CELL + CELL
CELL_ROWS ::
	`<div style="display: table-row">` +
	CELLS +
	`</div><div style="display: table-row">` +
	CELL +
	`</div>`
BOTTOM_ROW :: "display: table-row; vertical-align: bottom; height: 90px"
PASSED_BOTTOM :: "display: table-cell; vertical-align: bottom; display: table-row; height: 90px"
STATIC :: "position: static"
PIN :: `<div style="position: absolute; inset: 10px 20px 30px 40px; background: #ef4444"></div>`
PIN_CELL :: `<div style="display: table-cell">Cell<div>` + PIN + `</div></div>`
PIN_ROW :: `<div style="display: table-row">` + PIN_CELL + `</div>`
LAYERED :: `<div style="position: absolute; left: 10px; top: 5px; width: 90px; height: 60px; background: #ef4444"></div>`

// Case is style written on an instance, in a parent beside two more components. component and
// content are the root style and content of the component.
Case :: struct {
	style:     string,
	parent:    string,
	component: string,
	content:   string,
}

// PROP_CASES has a case for every property the engine supports, or says why it has none.
PROP_CASES := map[string]Case {
	"display"                   = {
		"display: grid; grid-template-columns: 1fr 1fr",
		ROW,
		WIDE,
		DOTS,
	},
	"flex-direction"            = {"flex-direction: row", ROW, WIDE, DOTS},
	"flex-wrap"                 = {"flex-direction: row; flex-wrap: wrap", ROW, SIZED, DOTS + DOT},
	"row-gap"                   = {"row-gap: 5px", ROW, SIZED, DOTS},
	"column-gap"                = {"flex-direction: row; column-gap: 5px", ROW, WIDE, DOTS},
	"align-items"               = {"align-items: flex-end", ROW, SIZED, DOT},
	"align-self"                = {"align-self: flex-end", ROW, SIZED, DOT},
	"justify-content"           = {"justify-content: flex-end", ROW, SIZED, DOT},
	"justify-items"             = {"display: grid; justify-items: end", ROW, SIZED, DOT},
	"justify-self"              = {"justify-self: end", GRID, SIZED, DOT},
	"align-content"             = {
		"flex-direction: row; flex-wrap: wrap; align-content: flex-end",
		ROW,
		"width: 50px; height: 60px",
		DOTS,
	},
	"grid-template-columns"     = {
		"display: grid; grid-template-columns: 30px 1fr",
		ROW,
		WIDE,
		DOTS,
	},
	"grid-template-rows"        = {
		"display: grid; grid-template-rows: 15px 10px",
		ROW,
		SIZED,
		DOTS,
	},
	"grid-auto-rows"            = {"display: grid; grid-auto-rows: 13px", ROW, SIZED, DOTS},
	"grid-auto-columns"         = {
		"display: grid; grid-auto-flow: column; grid-auto-columns: 25px",
		ROW,
		WIDE,
		DOTS,
	},
	"grid-auto-flow"            = {"display: grid; grid-auto-flow: column", ROW, WIDE, DOTS},
	"grid-template-areas"       = {
		`display: grid; grid-template-areas: 'a b'; grid-template-columns: 40px 40px`,
		ROW,
		WIDE,
		`<div style="grid-area: b; height: 10px; background: #ef4444"></div>`,
	},
	"grid-column-start"         = {"grid-column-start: 2", GRID, SIZED, DOT},
	"grid-column-end"           = {"grid-column-end: 3", GRID, SIZED, DOT},
	"grid-row-start"            = {"grid-row-start: 2", GRID, SIZED, DOT},
	"grid-row-end"              = {"grid-row-end: 3", GRID, SIZED, DOT},
	"flex-grow"                 = {"flex-grow: 0.5", ROW, SIZED, DOT},
	"flex-shrink"               = {"flex-shrink: 0", ROW, WIDE, DOT},
	"flex-basis"                = {"flex-basis: 100px", ROW, "width: 40px; height: 40px", DOT},
	"width"                     = {"width: 50%", ROW, "width: 20px; height: 40px", DOT},
	"height"                    = {"height: 50%", ROW, SIZED, DOT},
	"min-width"                 = {"min-width: 50%", ROW, SIZED, DOT},
	"max-width"                 = {"max-width: 10%", ROW, SIZED, DOT},
	"min-height"                = {"min-height: 60px", ROW, SIZED, DOT},
	"max-height"                = {"max-height: 30px", ROW, SIZED, DOT},
	"aspect-ratio"              = {
		"aspect-ratio: 2",
		COLUMN,
		"width: 60px; height: fit-content",
		DOT,
	},
	"position"                  = {"position: absolute; left: 30px; top: 20px", ROW, SIZED, DOT},
	"left"                      = {"position: relative; left: 15px", ROW, SIZED, DOT},
	"right"                     = {"position: absolute; right: 15px", ROW, SIZED, DOT},
	"top"                       = {"position: relative; top: 15px", ROW, SIZED, DOT},
	"bottom"                    = {"position: absolute; bottom: 15px", ROW, SIZED, DOT},
	"padding-top"               = {"padding-top: 7px", ROW, SIZED, DOT},
	"padding-right"             = {
		"padding-right: 7px",
		ROW,
		"width: fit-content; height: 40px",
		DOT,
	},
	"padding-bottom"            = {
		"padding-bottom: 7px",
		COLUMN,
		"width: 60px; height: fit-content",
		DOT,
	},
	"padding-left"              = {"padding-left: 7px", ROW, SIZED, DOT},
	"margin-top"                = {"margin-top: 7px", ROW, SIZED, DOT},
	"margin-right"              = {"margin-right: 7px", ROW, "width: 40px; height: 40px", DOT},
	"margin-bottom"             = {"margin-bottom: 7px", COLUMN, "width: 60px; height: 20px", DOT},
	"margin-left"               = {"margin-left: auto", ROW, "width: 40px; height: 40px", DOT},
	"transform"                 = {"transform: rotate(20deg)", ROW, SIZED, DOT},
	"translate"                 = {"translate: 10px 20px", ROW, SIZED, DOT},
	"rotate"                    = {"rotate: 20deg", ROW, SIZED, DOT},
	"scale"                     = {"scale: 1.5", ROW, SIZED, DOT},
	"transform-origin"          = {
		"transform: rotate(20deg); transform-origin: 0 0",
		ROW,
		SIZED,
		DOT,
	},
	"perspective"               = {"perspective: 60px", ROW, SIZED, TURNED},
	"perspective-origin"        = {
		"perspective: 60px; perspective-origin: 0 0",
		ROW,
		SIZED,
		TURNED,
	},
	"backface-visibility"       = {
		"transform: rotateY(180deg); backface-visibility: hidden",
		ROW,
		SIZED,
		DOT,
	},
	"isolation"                 = {
		"isolation: isolate",
		ROW,
		"width: 60px; height: 40px; background: none",
		`<div style="position: relative; z-index: -1; left: 30px; width: 60px; height: 30px; background: #ef4444"></div>`,
	},
	"visibility"                = {"visibility: hidden", ROW, SIZED, DOT},
	"box-sizing"                = {
		"box-sizing: content-box; padding: 5px; width: 40px; height: 20px",
		ROW,
		SIZED,
		DOT,
	},
	"z-index"                   = {"position: relative; left: 30px; z-index: 2", ROW, SIZED, DOT},
	"background-color"          = {"background-color: #22c55e", ROW, SIZED, DOT},
	"background-image"          = {
		"background-image: linear-gradient(#000, #fff)",
		ROW,
		SIZED,
		DOT,
	},
	"background-size"           = {
		"background-image: linear-gradient(#000, #fff); background-size: 10px 10px",
		ROW,
		SIZED,
		DOT,
	},
	"background-position"       = {
		"background-image: linear-gradient(#000, #fff); background-size: 30px 20px; background-repeat: no-repeat; background-position: 20px 10px",
		ROW,
		SIZED,
		DOT,
	},
	"background-position-x"     = {
		"background-image: linear-gradient(#000, #fff); background-size: 20px 10px; background-repeat: no-repeat; background-position-x: 15px",
		ROW,
		SIZED,
		DOT,
	},
	"background-position-y"     = {
		"background-image: linear-gradient(#000, #fff); background-size: 20px 10px; background-repeat: no-repeat; background-position-y: 15px",
		ROW,
		SIZED,
		DOT,
	},
	"background-repeat"         = {
		"background-image: linear-gradient(#000, #fff); background-size: 30px 30px; background-repeat: no-repeat",
		ROW,
		SIZED,
		DOT,
	},
	"background-clip"           = {
		"border: 5px solid rgba(0, 0, 0, 0.2); background-clip: padding-box",
		ROW,
		SIZED,
		DOT,
	},
	"background-origin"         = {
		"border: 5px solid rgba(0, 0, 0, 0.2); background-image: linear-gradient(90deg, #ef4444, #3b82f6); background-origin: border-box",
		ROW,
		SIZED,
		DOT,
	},
	"-webkit-background-clip"   = {
		"color: transparent; -webkit-background-clip: text",
		ROW,
		SIZED,
		WORDS,
	},
	"box-shadow"                = {"box-shadow: 0 4px 8px #000", ROW, SIZED, DOT},
	"opacity"                   = {"opacity: 0.4", ROW, SIZED, DOT},
	"filter"                    = {"filter: blur(4px)", ROW, SIZED, DOT},
	"backdrop-filter"           = {
		"position: absolute; left: 30px; backdrop-filter: invert(1)",
		ROW,
		"width: 60px; height: 40px; background: rgba(255, 0, 0, 0.2)",
		DOT,
	},
	"-webkit-backdrop-filter"   = {
		"position: absolute; left: 30px; -webkit-backdrop-filter: invert(1)",
		ROW,
		"width: 60px; height: 40px; background: rgba(255, 0, 0, 0.2)",
		DOT,
	},
	"mix-blend-mode"            = {"mix-blend-mode: multiply", ROW, SIZED, DOT},
	"clip-path"                 = {"clip-path: circle(12px)", ROW, SIZED, DOT},
	"mask"                      = {
		"mask: linear-gradient(90deg, #000, transparent)",
		ROW,
		SIZED,
		DOT,
	},
	"-webkit-mask"              = {
		"-webkit-mask: linear-gradient(90deg, #000, transparent)",
		ROW,
		SIZED,
		DOT,
	},
	"mask-image"                = {
		"mask-image: linear-gradient(90deg, #000, transparent)",
		ROW,
		SIZED,
		DOT,
	},
	"-webkit-mask-image"        = {
		"-webkit-mask-image: linear-gradient(90deg, #000, transparent)",
		ROW,
		SIZED,
		DOT,
	},
	"mask-size"                 = {MASK + "; mask-size: 20px 20px", ROW, SIZED, DOT},
	"-webkit-mask-size"         = {MASK + "; -webkit-mask-size: 20px 20px", ROW, SIZED, DOT},
	"mask-position"             = {MASK_TILE + "; mask-position: 15px 10px", ROW, SIZED, DOT},
	"-webkit-mask-position"     = {
		MASK_TILE + "; -webkit-mask-position: 15px 10px",
		ROW,
		SIZED,
		DOT,
	},
	"mask-repeat"               = {MASK_TILE, ROW, SIZED, DOT},
	"-webkit-mask-repeat"       = {
		MASK + "; mask-size: 20px 20px; -webkit-mask-repeat: no-repeat",
		ROW,
		SIZED,
		DOT,
	},
	"overflow-x"                = {"position: relative; overflow-x: hidden", ROW, SIZED, LAYERED},
	"overflow-y"                = {"position: relative; overflow-y: hidden", ROW, SIZED, LAYERED},
	"list-style-type"           = {"list-style-type: square", ROW, WIDE, ITEM},
	"outline-width"             = {"outline: 3px solid #000; outline-width: 6px", ROW, SIZED, DOT},
	"outline-style"             = {
		"outline: 3px solid #000; outline-style: dashed",
		ROW,
		SIZED,
		DOT,
	},
	"outline-color"             = {
		"outline: 3px solid #000; outline-color: #22c55e",
		ROW,
		SIZED,
		DOT,
	},
	"outline-offset"            = {
		"outline: 3px solid #000; outline-offset: 4px",
		ROW,
		SIZED,
		DOT,
	},
	"color"                     = {"color: #22c55e", ROW, SIZED, WORDS},
	"font-family"               = {"font-family: Funnel Display", ROW, SIZED, WORDS},
	"font-size"                 = {"font-size: 11px", ROW, SIZED, WORDS},
	"font-weight"               = {"font-weight: 800", ROW, SIZED, WORDS},
	"font-style"                = {"font-style: italic", ROW, SIZED, WORDS},
	"line-height"               = {"line-height: 12px", ROW, SIZED, WORDS},
	"letter-spacing"            = {"letter-spacing: 2px", ROW, SIZED, WORDS},
	"word-spacing"              = {"word-spacing: 9px", ROW, WIDE, WORDS},
	"text-indent"               = {"text-indent: 9px", ROW, SIZED, WORDS},
	"text-align"                = {"text-align: right", ROW, SIZED, WORDS},
	"text-align-last"           = {"text-align-last: right", ROW, SIZED, WORDS},
	"text-decoration-line"      = {"text-decoration-line: underline", ROW, SIZED, WORDS},
	"text-decoration-style"     = {
		"text-decoration: underline; text-decoration-style: dotted",
		ROW,
		SIZED,
		WORDS,
	},
	"text-decoration-color"     = {
		"text-decoration: underline; text-decoration-color: #ef4444",
		ROW,
		SIZED,
		WORDS,
	},
	"text-decoration-thickness" = {
		"text-decoration: underline; text-decoration-thickness: 4px",
		ROW,
		SIZED,
		WORDS,
	},
	"text-decoration-skip-ink"  = {
		"text-decoration: underline; text-underline-offset: 0; text-decoration-skip-ink: none",
		ROW,
		SIZED,
		`Jumpy gypsy`,
	},
	"text-underline-offset"     = {
		"text-decoration: underline; text-underline-offset: 4px",
		ROW,
		SIZED,
		WORDS,
	},
	"text-transform"            = {"text-transform: uppercase", ROW, SIZED, WORDS},
	"text-shadow"               = {"text-shadow: 2px 2px 0 #ef4444", ROW, SIZED, WORDS},
	"white-space"               = {"white-space: nowrap", ROW, SIZED, WORDS},
	"word-break"                = {
		"word-break: break-all",
		ROW,
		"width: 30px; height: 40px",
		WORDS,
	},
	"overflow-wrap"             = {
		"overflow-wrap: anywhere",
		ROW,
		"width: 30px; height: 40px",
		WORDS,
	},
	"word-wrap"                 = {
		"word-wrap: break-word",
		ROW,
		"width: 30px; height: 40px",
		WORDS,
	},
	"text-wrap"                 = {"text-wrap: nowrap", ROW, SIZED, WORDS},
	"text-wrap-mode"            = {"text-wrap-mode: nowrap", ROW, SIZED, WORDS},
	"text-wrap-style"           = {
		"text-wrap-style: balance",
		ROW,
		"width: 120px; height: 40px",
		WORDS,
	},
	"font-variant-numeric"      = {
		"font-variant-numeric: tabular-nums",
		ROW,
		WIDE,
		"<p>1111 0101</p>",
	},
	"font-feature-settings"     = {
		`font-feature-settings: 'zero' 1`,
		ROW,
		WIDE,
		"<p>1000 0101</p>",
	},
	"font-variation-settings"   = {"font-variation-settings: 'wght' 800", ROW, SIZED, WORDS},
	"-webkit-text-stroke-width" = {
		"-webkit-text-stroke-width: 2px; -webkit-text-stroke-color: #ef4444",
		ROW,
		SIZED,
		WORDS,
	},
	"-webkit-text-stroke-color" = {
		"-webkit-text-stroke: 2px #ef4444; -webkit-text-stroke-color: #3b82f6",
		ROW,
		SIZED,
		WORDS,
	},
	"text-box-trim"             = {
		"display: block; line-height: 2; text-box-trim: trim-both",
		BLOCK,
		SIZED,
		WORDS,
	},
	"text-box-edge"             = {
		"display: block; text-box-trim: trim-both; text-box-edge: cap alphabetic",
		BLOCK,
		SIZED,
		WORDS,
	},
}

// NO_CASE are the properties that do nothing on an instance, which is a box.
NO_CASE := map[string]string {
	"object-fit"          = "only for images",
	"object-position"     = "only for images",
	"fill"                = "only for svgs",
	"stroke"              = "only for svgs",
	"line-clamp"          = "only for elements that hold just text",
	"text-overflow"       = "only for elements that hold just text",
	"list-style-position" = "markers are always outside",
	"list-style-image"    = "markers are never images",
	"transform-style"     = "3D transforms are always flat",
	"vertical-align"      = "an instance is never inline",
}

ITEM :: `<div style="display: list-item; margin-left: 40px">Item</div>`
MASK :: "mask-image: linear-gradient(90deg, #000, transparent)"
MASK_TILE :: MASK + "; mask-size: 20px 20px; mask-repeat: no-repeat"
SHAPE :: `<svg width="20" height="20" viewBox="0 0 20 20"><path d="M2 2h16v16z"/></svg>`

// MORE_CASES are other values and places that once drew an instance unlike its div.
MORE_CASES := []Case {
	{"", ROW, WIDE, DOT},
	{"", BLOCK, SIZED, DOT},
	{"", BLOCK, "width: 60px; height: fit-content; overflow: hidden", DOTS + DOTS},
	{"", GRID, SIZED, DOT},
	{"flex-shrink: 0", COLUMN, TALL, DOT},
	{"flex-shrink: 3", ROW, WIDE, DOT},
	{"flex: none", ROW, WIDE, DOT},
	{"flex: 1", ROW, SIZED, DOT},
	{"flex: 1", COLUMN, SIZED, DOT},
	{"flex: 1", ROW, "width: 90px; height: 40px", LONG},
	{"flex: 1", COLUMN, "width: 60px; height: 50px", LONG},
	{"flex-grow: 1", ROW, "width: 90px; height: 40px", LONG},
	{"flex: 1", ROW, FITS, DOT},
	{"flex-grow: 1", ROW, FITS, DOT},
	{"flex-grow: 1", COLUMN, "width: 60px; height: 20px", DOT},
	{"flex: 0 0 80px", ROW, WIDE, DOT},
	{"flex: 1 1 120px", ROW, SIZED, DOT},
	{"flex-basis: 50%", ROW, "width: 20px; height: 40px", DOT},
	{"max-width: calc(10% + 10px)", ROW, SIZED, DOT},
	{"min-width: calc(10% + 60px)", ROW, SIZED, DOT},
	{"margin: 0 auto", BLOCK, "width: 60px; height: 20px", DOT},
	{"width: 100%; height: auto; aspect-ratio: 4", COLUMN, SIZED, DOT},
	{"width: 80px; aspect-ratio: 2", COLUMN, "width: 60px; height: fit-content", DOT},
	{"width: min-content", ROW, SIZED, WORDS},
	{"width: auto", COLUMN, SIZED, DOT},
	{"width: fit-content", COLUMN, SIZED, DOT},
	{"height: auto", ROW, SIZED, DOT},
	{"width: 100%; height: 100%", ROW, SIZED, DOT},
	{"display: none", ROW, SIZED, DOT},
	{"position: absolute; inset: 10px; width: auto; height: auto", ROW, SIZED, DOT},
	// What the component's root sets itself, alone and undone by the instance.
	{"", ROW, WIDE + "; flex-shrink: 0", DOT},
	{"", ROW, WIDE + "; flex: none", DOT},
	{"flex-shrink: 1", ROW, WIDE + "; flex-shrink: 0", DOT},
	{"", COLUMN, "width: 60px; height: fit-content; aspect-ratio: 2", DOT},
	{"width: 80px", COLUMN, "width: 60px; height: fit-content; aspect-ratio: 2", DOT},
	{"opacity: 1", ROW, SIZED + "; opacity: 0.4", DOT},
	{"filter: none", ROW, SIZED + "; filter: blur(4px)", DOT},
	{"", ROW, SIZED + "; filter: blur(4px)", DOT},
	{"opacity: 0.5", ROW, SIZED + "; filter: blur(4px)", DOT},
	{"mix-blend-mode: normal", ROW, SIZED + "; mix-blend-mode: multiply", DOT},
	// A layer under the content of the root goes under the root itself, unless that is isolated.
	{"position: relative", BLOCK, SIZED, UNDER},
	{"position: relative; isolation: isolate", BLOCK, SIZED, UNDER},
	{"", BLOCK, SIZED + "; position: relative; isolation: isolate", UNDER},
	// The line breaks between inline layers are spaces.
	{"display: block", BLOCK, "width: 100px; height: fit-content", PIECES},
	{"", BLOCK, "width: 100px; height: fit-content; display: block; text-align: center", PIECES},
	// Parts of a table.
	{"display: table-cell; vertical-align: bottom", TABLE, FITS, WORDS},
	{"", TABLE, FITS + "; display: table-cell; padding: 5px", WORDS},
	{"display: table-row", TABLE, FITS, CELLS},
	{"", TABLE, FITS + "; display: table-row", CELLS},
	{"display: table-row-group", TABLE, FITS, CELL_ROWS},
	{"", TABLE, FITS + "; display: table-row-group", CELL_ROWS},
	// A cell takes the alignment around it only where the same div does, and its own over it.
	{"display: table-cell", BOTTOM_ROW, FITS, WORDS},
	{"display: table-cell; vertical-align: top", BOTTOM_ROW, FITS, WORDS},
	{"", BOTTOM_ROW, FITS + "; display: table-cell; vertical-align: middle", WORDS},
	{"display: table-cell", PASSED_BOTTOM, FITS, WORDS},
	{"display: table-cell; vertical-align: top", PASSED_BOTTOM, FITS, WORDS},
	// Without a box that can hold them, absolute layers go against the one around the parent.
	{"display: contents", STATIC, FITS, WORDS + PIN},
	{"", STATIC, FITS + "; display: contents", "<div>" + WORDS + PIN + "</div>"},
	{"display: contents", BLOCK, FITS, WORDS + PIN},
	{"display: table", STATIC, FITS, PIN_ROW},
	{"display: table-row", STATIC + "; " + TABLE, FITS, PIN_CELL + CELL},
	{"display: table-row-group", STATIC + "; " + TABLE, FITS, PIN_ROW + CELL_ROWS},
	{"display: table-cell", STATIC + "; " + TABLE, FITS + "; position: relative", WORDS + PIN},
}

Library :: struct {
	using lib:  design.Library,
	components: map[i64]design.Component,
}

library_make :: proc() -> ^Library {
	library := new(Library)
	library.data = library
	library.component = proc(data: rawptr, file: i64) -> (design.Component, bool) {
		component, ok := (^Library)(data).components[file]
		return component, ok
	}
	library.named = proc(data: rawptr, key: string) -> []i64 {
		files := make([dynamic]i64)
		for file, component in (^Library)(data).components {
			if design.component_key(component.name) == key do append(&files, file)
		}

		return files[:]
	}
	library.names = proc(data: rawptr) -> []string {
		return nil
	}

	return library
}

frame_of :: proc(
	t: ^testing.T,
	library: ^Library,
	file: i64,
	name, style, html: string,
) -> design.Document {
	styles := make(design.Styles)
	for decl in design.parse_style_attr(style) {
		styles[decl.prop] = decl.value
	}

	doc, _, err := design.new_document(file, name, styles)
	if err != "" do testing.fail_now(t, fmt.tprintf("%s: %s", style, err))

	into := design.Into {
		parent_id = doc.root.id,
	}
	doc, _, err = design.insert_html(doc, into, html, &library.lib)
	if err != "" do testing.fail_now(t, fmt.tprintf("%s: %s", html, err))

	stored, store_err := design.store_frame(doc, &library.lib)
	if store_err != "" do testing.fail_now(t, store_err)
	loaded, load_err := design.load_stored(stored, &library.lib)
	if load_err != "" do testing.fail_now(t, load_err)

	return loaded
}

component_add :: proc(t: ^testing.T, library: ^Library, file: i64, name, style, html: string) {
	library.components[file] = design.Component {
		file = file,
		name = name,
		doc  = frame_of(t, library, file, name, style, html),
	}
}

drawn :: proc(t: ^testing.T, library: ^Library, doc: design.Document) -> []u8 {
	render.picture_start(design.expand_frame(doc, &library.lib))

	for _ in 0 ..< 500 {
		pixels, ready := render.picture_draw(1, 0, 0, FRAME_W, FRAME_H)
		if ready {
			render.picture_stop()
			return slice.clone(pixels)
		}

		render.host_poll()
	}

	testing.fail_now(t, "the renderer never settled")
}

pixels_apart :: proc(a, b: []u8) -> int {
	apart := 0
	a_pixels := slice.reinterpret([]u32, a)
	b_pixels := slice.reinterpret([]u32, b)
	for pixel, pixel_idx in a_pixels {
		if pixel == b_pixels[pixel_idx] do continue

		i := pixel_idx * 4
		for channel in 0 ..< 4 {
			if abs(int(a[i + channel]) - int(b[i + channel])) > TOLERANCE {
				apart += 1
				break
			}
		}
	}

	return apart
}

Drawn_Case :: struct {
	instance: []u8,
	detached: []u8,
	div:      []u8,
	// plain is the div without the instance's style.
	plain:    []u8,
}

draw_case :: proc(t: ^testing.T, item: Case) -> Drawn_Case {
	FRAME :: "width: 320px; height: 240px; padding: 30px; background: #ffffff"
	ROOT :: "background: #3b82f6; "

	library := library_make()
	root := strings.concatenate({ROOT, item.component})
	component_add(t, library, COMPONENT_FILE, "Item", root, item.content)
	component_add(t, library, SIBLING_FILE, "Sibling", ROOT + SIZED, MARK)

	in_parent :: proc(item: Case, child: string) -> string {
		return fmt.aprintf(
			`<div style="position: relative; width: 200px; height: 100px; background: #e2e8f0; %s">%s<Sibling/><Sibling/></div>`,
			item.parent,
			child,
		)
	}

	instance := fmt.aprintf(`<Item data-name="item" style="%s"/>`, item.style)
	// A component's root is a flex column, and one that fits its content still stretches.
	fitted, _ := strings.replace_all(root, "fit-content", "auto")
	plain := fmt.aprintf(`display: flex; flex-direction: column; %s`, fitted)
	div := fmt.aprintf(`<div style="%s; %s">%s</div>`, plain, item.style, item.content)
	undone := fmt.aprintf(`<div style="%s">%s</div>`, plain, item.content)

	host := frame_of(t, library, 1, "Host", FRAME, in_parent(item, instance))
	result: Drawn_Case
	result.instance = drawn(t, library, host)
	result.div = drawn(t, library, frame_of(t, library, 1, "Host", FRAME, in_parent(item, div)))
	result.plain = drawn(
		t,
		library,
		frame_of(t, library, 1, "Host", FRAME, in_parent(item, undone)),
	)

	for visited in design.all_nodes(host.root) {
		base := design.base_of(visited.node)
		if base.name != "item" do continue

		detached, err := design.detach(host, base.id, &library.lib)
		if err != "" do testing.fail_now(t, err)
		result.detached = drawn(t, library, detached.doc)
		break
	}

	return result
}

expect_same :: proc(t: ^testing.T, item: Case) -> Drawn_Case {
	result := draw_case(t, item)
	description := fmt.tprintf(
		"%q on a component with %q in a parent with %q",
		item.style,
		item.component,
		item.parent,
	)

	apart := pixels_apart(result.instance, result.div)
	testing.expectf(t, apart == 0, "%s: %d px unlike the same div", description, apart)
	apart = pixels_apart(result.detached, result.div)
	testing.expectf(t, apart == 0, "%s: detached, %d px unlike the same div", description, apart)

	return result
}

@(test)
instances_draw_like_divs :: proc(t: ^testing.T) {
	fonts := FONTS
	testing.expect(t, render.host_open(fonts[:]))
	render.host.font_resolve = render.families_resolve
	testing.expect(t, render.renderer_init(FRAME_W, FRAME_H, 1))

	for content in ([]string{DOT, "Hidden text"}) {
		library := library_make()
		component_add(t, library, COMPONENT_FILE, "Item", SIZED, content)
		host := frame_of(t, library, 1, "Host", SIZED, `<Item hidden style="display: contents"/>`)
		detached, err := design.detach(
			host,
			design.base_of(host.root.children[0]).id,
			&library.lib,
		)
		if err != "" do testing.fail_now(t, err)
		blank := drawn(t, library, frame_of(t, library, 1, "Host", SIZED, `<div hidden></div>`))
		testing.expect(t, pixels_apart(blank, drawn(t, library, host)) == 0)
		testing.expect(t, pixels_apart(blank, drawn(t, library, detached.doc)) == 0)

		visible := frame_of(t, library, 1, "Host", SIZED, `<Item style="display: contents"/>`)
		testing.expect(t, pixels_apart(blank, drawn(t, library, visible)) > 0)
	}

	props := supported_props()
	for prop in props {
		item, has_case := PROP_CASES[prop]
		if !has_case {
			_, exempt := NO_CASE[prop]
			testing.expectf(t, exempt, "no case for %s: add one to PROP_CASES", prop)
			continue
		}

		result := expect_same(t, item)
		// A case whose style draws nothing would pass whatever the instance does with it.
		changes := pixels_apart(result.div, result.plain) > 0
		names_prop := strings.contains(item.style, prop)
		testing.expectf(t, changes && names_prop, "the case for %s doesn't test it", prop)
		free_all(context.temp_allocator)
	}

	for item in MORE_CASES {
		expect_same(t, item)
	}

	for item in REPEATED {
		expect_repeated_same(t, item)
	}
}

// Repeated is a component placed at each %s of a page, in places that draw it differently.
Repeated :: struct {
	component, content, page: string,
}

REPEATED := []Repeated {
	{
		"display: table-cell",
		WORDS,
		`<div style="display: table; border-spacing: 4px"><div style="` +
		PASSED_BOTTOM +
		`">%s</div>` +
		`<div style="display: table-cell; vertical-align: top; display: table-row; height: 40px">%s</div>` +
		`<div style="` +
		BOTTOM_ROW +
		`">%s</div></div>`,
	},
	{
		"display: contents",
		"<div>" + PIN + "</div>",
		`<div style="position: relative; width: 200px; height: 80px">%s</div>` +
		`<div style="position: relative; width: 120px; height: 60px"><div>%s</div></div>` +
		`<div style="position: relative; width: 90px; height: 70px"><div style="width: 9px">%s</div></div>`,
	},
}

expect_repeated_same :: proc(t: ^testing.T, item: Repeated) {
	FRAME :: "width: 320px; height: 240px; background: #ffffff"
	library := library_make()
	style := strings.concatenate({FITS, "; background: #3b82f6; ", item.component})
	component_add(t, library, COMPONENT_FILE, "Item", style, item.content)

	fitted, _ := strings.replace_all(style, "fit-content", "auto")
	div := fmt.tprintf(`<div style="%s">%s</div>`, fitted, item.content)
	div_page, _ := strings.replace_all(item.page, "%s", div)
	divs := drawn(t, library, frame_of(t, library, 1, "Host", FRAME, div_page))

	placed_page, _ := strings.replace_all(item.page, "%s", `<Item data-name="item"/>`)
	host := frame_of(t, library, 1, "Host", FRAME, placed_page)
	for detached in 0 ..= strings.count(item.page, "%s") {
		apart := pixels_apart(drawn(t, library, host), divs)
		testing.expectf(
			t,
			apart == 0,
			"%q repeated, %d detached: %d px unlike the same divs",
			item.component,
			detached,
			apart,
		)
		for visited in design.all_nodes(host.root) {
			instance := visited.node.(^design.Instance) or_continue
			result, err := design.detach(host, instance.id, &library.lib)
			if err != "" do testing.fail_now(t, err)
			host = result.doc
			break
		}
	}
}

// supported_props are the properties the engine applies to a box or its text, sorted.
supported_props :: proc() -> []string {
	props := make([dynamic]string)
	append(&props, ..design.BOX_PROPS)
	for prop in design.TEXT_PROPS {
		append(&props, prop)
	}

	slice.sort(props[:])
	return slice.unique(props[:])
}
