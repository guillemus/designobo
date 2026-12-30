# themes

The theme tab, the theme editor over the window, and what other screens read of a theme.

## For the dashboard

`home` may depend on `themes`. The theme panel and theme editor use:

| | |
| --- | --- |
| `stored_theme(mut a.db, row) -> design.Theme` | A theme's row (`db.ThemeRow`) with its values |
| `css_vars(css) -> Map<str, design.ThemeVar>` | The values of a preset: `library.theme_presets()` gives `(name, css)` |
| `theme_db_vars(vars) -> Vec<db.ThemeVar>` | The values as `db.theme_create` takes them |
| `free_theme_name(mut a.db, base) -> str` | "Acme copy", or "Acme copy 2" when it's taken |
| `PRESET_GUIDELINES` | The guidelines of presets and new themes |
| `theme_tone(vars, "primary", dark) -> design.Color` | A colour of the theme, clear when it has none |
| `theme_px(vars, "radius", dark, 6.0) -> f64` | A length in px, or the last argument |
| `theme_dots(vars, dark)` | The four colours it's known by, for `kit.dots` |
| `font_family_of(value) -> str` | "Inter" of "'Inter', sans-serif"; `design.theme_value(vars, "font-sans", dark)` gives the value |

`vars` in the last four is an `Option<design.Theme>`, as in `design`: keep a card's theme as one, so it isn't copied.

- `dk_press` is `pickers.on_press(mut v) { rect => msg }`, after the box: it acts as the button goes down, or on Enter
  and Space.
- `theme_editor_ui` isn't yours to draw: `desktop` draws `themes.draw_over`. Open the editor with
  `core.ask(mut a, .EditTheme(id))` or `core.ask(mut a, .NewTheme { from, name, guidelines })`.


## For the inspector

The panel is the inspector's; these draw inside it. They only read.

| | |
| --- | --- |
| `on_tab(s) -> bool` | Whether the Theme tab is the one shown. Change it with `Host.from_themes<M>(.Tab(true))` |
| `draw_tab(..)` | The tab's rows |
| `save_bar_h(s, a) -> f32` | How tall the save bar is, 0 without changes: leave it that room under the rows |
| `save_bar(a, mut v)` | The number of changes, Discard and Save |
| `frame_theme_section(a, frame, mut v)` | A frame's Light/Dark mode switch, in the Design tab |

## For desktop

Once a turn, in this order:

```blood
d.pickers.theme = themes.shown(d.themes, d.a)
pickers.tick(mut d.pickers, mut d.a, mut d.kit)
for change in pickers.changes_take(mut d.pickers) { themes.picked(mut d.themes, mut d.a, change) }
for event in sh.events { if event is .Down { x, y, button: .Left, clicks: _, mods: _, over: _, first_mouse: _ } { themes.press(mut d.themes, x, y) } }
themes.tick(mut d.themes, mut d.a, mut d.kit)
if themes.paste_take(mut d.themes) { themes.pasted(mut d.themes, mut d.a, shell.clipboard_text()) }
pickers.want_faces(mut d.pickers, themes.faces(d.themes, d.a))
```

And call `themes.picker_asked(mut d.themes, m)` with each `pickers.Msg`, before `pickers.on`.

Without `press`, popovers stay open when something else is pressed.

What waits for the dialog about unsaved changes needs nothing: `tick` sees it close, and goes on if the changes were
saved or dropped (`core.theme_draft_save`, `core.theme_draft_drop`).
