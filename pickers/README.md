# pickers

The colour and font pickers, and the small parts every panel of values is made of. `themes`, `inspector` and `panels`
may use this package; it uses none of them.

## Opening a picker

Put the call right after the box that opens it. It acts as the button goes down, opens beside that box, and closes
the picker when it's already open on the same thing. There's no message to handle: it goes to `pickers.on` by itself.

```blood
pickers.color_bar(mut v, "fill", pickers.color_open(p, target)) { mut v =>
    pickers.color_swatch(mut v, "swatch", target, "Fill", color, true)
    pickers.hex_input(mut v, k, "hex", color, "Fill", 0) { move typed => Host.from_inspector<M>(.Hex { id: id.clone(), typed: move typed }) }
    pickers.alpha_input(mut v, k, "alpha", color.a, 0) { move typed => Host.from_inspector<M>(.Alpha { id: id.clone(), typed: move typed }) }
}

v.row("family", box) { mut v => .. }
pickers.opens_font(mut v, pickers.FontTarget.Layer(id.clone()), text.font_family, text.font_weight)

v.row(name, box) { mut v => .. }
pickers.opens_color(mut v, pickers.Target.ThemeVar(name.clone()), name, color)
```

| Target | What picking does |
| --- | --- |
| `Target.Page` | The canvas's colour, shown while dragging and saved at the end |
| `Target.Style { id, prop }` | `background`, `border-color` or `color` of a layer, as one undo step when a drag ends |
| `Target.ThemeVar(name)` | A `Change.ThemeColor`, while dragging too |
| `FontTarget.Layer(id)` | `font-family` and `font-weight` of a layer, as one undo step |
| `FontTarget.ThemeVar(slot)` | A `Change.ThemeFont` |

- `color_open(p, target)` and `font_open(p, target)` say whether to draw the control as open.
- When the picker needs another place than beside the control, such as the theme editor's popovers, send
  `pickers.Msg.OpenColor(pickers.ColorAsk { target, title, color, anchor })` or `.OpenFont(FontAsk { .. })`, from
  `pickers.on_press(mut v) { rect => .. }`.
- `pickers.Msg.Close` closes whichever is open.
- They close by themselves on a press outside (the inspector's panel is no outside), on Escape, and when what they're
  for isn't there any more: another selection or page, focus mode, or the theme editor or tab closed.

## What themes does

`desktop`, each turn:

```blood
d.pickers.theme = themes.shown(d.themes, d.a)                   // before pickers.tick: pickers.ThemeShown
pickers.tick(mut d.pickers, mut d.a, mut d.kit)
for change in pickers.changes_take(mut d.pickers) { themes.picked(mut d.themes, mut d.a, change) }
themes.tick(mut d.themes, mut d.a, mut d.kit)
pickers.want_faces(mut d.pickers, themes.faces(d.themes, d.a))  // the fonts the theme editor draws in
```

So `themes` has three functions more:

- `shown(s, a) -> pickers.ThemeShown`: whether the theme tab is showing, the shadows' popover is open, and the mode edited.
- `picked(mut s, mut a, change: pickers.Change) needs { core.Host }`: puts a `ThemeColor` or `ThemeFont` in the editor's
  draft when it's open, else in the tab's (`core.theme_draft_set`), and shows the theme tab on `ThemeTab`.
  "shadow-color" sets all the shadows.
- `faces(s, a) -> Vec<pickers.FaceWant>`: the fonts and weights the tab and the editor show. `inspector.faces` gives the
  selected text's.

`pickers.draw_over` goes after `themes.draw_over`, so a picker opened from the theme editor is over it.

## What desktop does

Besides the calls above, each turn, after every `tick` and `want_faces` and before the canvas is drawn:

```blood
pickers.faces_load(mut d.pickers, mut d.a, mut sh)
for job in move pickers.jobs_take(mut d.pickers) { .. }   // on a thread: pickers.job_run(job), then pickers.job_done(..)
```

- The jobs download fonts, so more than one thread should do them.
- `d.pickers.scanned = true` once the computer's fonts were looked for: until then "Installed" says it's looking.
- `a.over.pressed` is any button held anywhere, on widgets too, also when it went down and up in one turn. Drags and
  presses outside depend on it.
- While `is_open`, the Tab key and the like are the widgets', not the canvas's. While `font_shown`, no key is the
  canvas's; with the colour picker, only while nothing has the focus.
- Files dropped while `font_shown` go to `files_picked`, like those of the file panel (`PickFiles` to `.Fonts`).

## Texts in other fonts

```blood
kit.label(mut v, family, kit.Text { variant: .Compact, face: pickers.face(p, family, 400), width: .Fill })
```

`face` gives 0, the app's own font, until the font is loaded; it's drawn again when it is. `faces.blood` keeps them: ui has
235 places for them, and the font unused for longest gives its place to a new one.

## Files

| | |
| --- | --- |
| `pickers.blood` | The state, the messages, opening and closing |
| `color_picker.blood`, `hsv.blood`, `nodes.blood` | The colour picker, its colours, and what it reads of a layer |
| `font_picker.blood`, `font_items.blood`, `font_draw.blood` | The font picker: what it does, its list, and how it's drawn |
| `faces.blood`, `jobs.blood` | Fonts among the window's, and downloading them |
| `parts.blood`, `values.blood` | What the panels share |

## Values

| | |
| --- | --- |
| `format_num(12.5)` | "12.50" |
| `number_of(typed, was)`, `percent_of(typed)` | the number typed |
| `css_color(c)`, `hex_text(c)`, `alpha_text(a)`, `color_text(c)` | "#1a2b3c80", "1A2B3C", "50%", "#1A2B3C 50%" |
| `hex_parse(typed, was)`, `alpha_parse(typed, was)` | what `hex_input` and `alpha_input` were typed |
| `weight_name(600)`, `font_family_of("'Inter', sans-serif")` | "Semibold", "Inter" |
| `luminance(c)`, `readable_on(fill, backdrop, first, second)` | which of two colours reads better |

Those that read a typed text give `.None` when it isn't a value or it's the same one: then do nothing, and the field
shows the old value again.

## Parts

| | |
| --- | --- |
| `section(mut v, key, name) { .. }` | A line, a title, and rows 8 points apart |
| `section_to_add(mut v, key, name, msg)` | Only the title, with a plus: "Add fill" |
| `section_to_remove(mut v, key, name, msg) { .. }` | With a minus: "Remove fill" |
| `token_section(mut v, key, name, changed) { .. }` | The theme tab's, with a dot when `changed` |
| `group(mut v, key, name, width) { .. }`, `pair(mut v, key) { .. }` | A small name over fields; two side by side, `HALF_W` each |
| `title_row(..)`, `title_row_named(..)` | What's selected; the second with the name in a field, for `new_name` |
| `row_action(mut v, key, icon, tip, ROW_H, msg)` | The small icon at the end of a row |
| `num_field(mut v, k, key, "W", value, "Width", scope) { typed => .. }` | A number, for `number_of` |
| `color_bar`, `color_swatch`, `hex_input`, `alpha_input` | A colour's row |
| `swatch(mut v, key, color, 14.0)` | A colour in a square: 14 in rows, 16 in bars |
| `changed_dot`, `menu_heading`, `icon_lit`, `on_press` | |

The hairline is `kit.rule(mut v, theme.LINE)`, "Light | Dark" is `kit.segmented`, and a theme's four dots are `kit.dots`.
