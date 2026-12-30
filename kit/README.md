# kit

Designobo's widgets on Blood's `ui`. Icons, type styles and
surfaces come from `look`, colours and sizes from `theme`. Boxes, scroll areas, images and
canvases are `ui`'s own: `v.row`, `v.col`, `v.stack`, `v.scroll`, `v.image`.

## An app

```blood
pub enum Msg {
    Kit(kit.Event)          // what the widgets say to the kit
    Save
    Rename(str)
}

impl kit.Host for Msg { fn from_kit(move e: kit.Event) -> Msg { .Kit(e) } }

pub struct App {
    kit: kit.State = kit.State {}   // open menus, the text being edited, tooltips, drags
    name: str = ""
}

fn draw(app: App, mut v: ui.View<Msg>) {
    kit.root(mut v, app.kit) { mut v =>
        screen(app, mut v)
        // Menus, popovers, dialogs and layers go after the screen, straight inside root.
        kit.menu(mut v, app.kit, "more", kit.MenuBox {}) { mut m =>
            m.item("Save", kit.Item { shortcut: "⌘S" }, Msg.Save)
        }
    }
}

fn on(mut app: App, move msg: Msg, move cmds: ui.Cmds<Msg>) -> ui.Cmds<Msg> {
    match move msg {
        .Kit(e) => app.kit.on(move e)
        .Save => {}
        .Rename(name) => app.name = name
    }
    cmds
}
```

The window's loop gives the kit every input first, and asks it after each step:

```blood
if !app.kit.before_event(mut scene, ev) { let _ = window.route_event_with(ev, mut scene, mut app, draw, on) }
...
let kind = scene.step_host_with(app, mut window, draw)
for ev in app.kit.after_step(mut scene) {
    if !app.kit.before_input(mut scene, ev) { scene.input_with(mut app, ev, draw, on) }
}
// Step again if there were any, or if scene.wants_frame_now(). app.kit.wake_ns() says when the next tick is needed.
```

`before_input` is the same as `before_event` for a `ui.Input`, for tests and scripts. `kit_tests.blood` has a
whole loop to copy.

Rules:

- A widget takes `mut v`, then `app.kit` if it needs it, then its key, what it shows, its options and its message.
- Options are structs whose defaults are what most screens want: write only what's different.
- Keys are unique among siblings. `kit.label`, `kit.text` and `kit.icon` need none.
- Menus and popovers are called by a name, unique in the window.
- `kit.CLEAR` is no colour. `kit.ink(c)` turns a `design.Color` into a `ui.Color`: use it always, since
  `ui` blends translucent colours in another way than Designobo.

## Layout

```blood
let back = v.style(ui.Style { bg: .Some(kit.ink(theme.SURFACE)) })
v.col("panel", ui.Box { w: .Fixed { pt: 240.0 }, h: .Fill, gap: 8.0, pad: ui.Insets.all(12.0), style: back }) { mut v =>
    v.row("head", ui.Box { h: .Hug, gap: 8.0, align: .Center }) { mut v => .. }
}
```

grow is `.Fill`, fit is `.Hug`, fixed is `.Fixed { pt }`. A box is `.Fill` wide and `.Hug` tall by default.
A border isn't part of the padding: a box with one and `pad` 8 has its content at 8, not at 9.

A surface with its fill, line, corners and shadow:

```blood
v.col("card", ui.Box { pad: ui.Insets.all(16.0), style: v.style(kit.surface(.Card)) }) { mut v => .. }
```

A box at a place of the window, for what goes over the canvas. Put it in a stack that fills the window:

```blood
kit.at(mut v, "play", ui.Rect.new(x, y, 48.0, 48.0), ui.Box { align: .Center, justify: .Center }) { mut v => .. }
```

## Text

```blood
kit.label(mut v, "Layers", kit.Text { weight: .Semibold })
kit.label(mut v, name, kit.Text { variant: .Label, tone: .Muted, width: .Fill })   // cut with "…"
kit.text(mut v, long, 300.0, kit.Text { tone: .Secondary })                        // broken at 300 points
let w = kit.text_width(mut v, name, kit.Text {})
kit.label(mut v, "12", kit.Text { line: 16.0 })                                    // in a line of another height
```

## Icons

```blood
kit.icon(mut v, .Search, 16.0, theme.MUTED)
```

## Buttons

```blood
kit.button(mut v, "save", "Save", kit.Button { kind: .Primary, icon: .Check }, Msg.Save)
kit.button(mut v, "open", "Open", kit.Button { chevron: true, width: .Fill }, Msg.Open)
kit.icon_button(mut v, "copy", .Copy, kit.IconButton { tip: "Copy  ⌘C", on: copied }, Msg.Copy)
```

A tooltip for any other control: `kit.tip(mut v, "Zoom")` right after it.

## Keys and rules

```blood
kit.kbd(mut v, "⇧⌘F")
kit.rule(mut v)
```

## Fields

```blood
kit.field(mut v, app.kit, "name", app.name, kit.Field { style: .Boxed, placeholder: "Name" }) { move text => Msg.Rename(text) }
kit.field(mut v, app.kit, "w", width, kit.Field { prefix: "W", revision: node.revision }) { move text => Msg.Width(text) }
```

The message comes on Enter, and on leaving with another text. Escape puts the old text back.

Change `revision` when the value changed from outside (another selection, undo): a field being edited
only takes a new value then.

Several lines: the message comes at every change, and Enter starts a line.

```blood
kit.text_area(mut v, app.kit, "notes", app.notes, kit.Field { style: .Filled, rows: 3, max_rows: 12 }) { move text => Msg.Notes(text) }
```

## Choices

```blood
kit.segmented(mut v, "mode", ["Light", "Dark"], app.mode) { i => Msg.Mode(i) }
kit.slider(mut v, app.kit, "volume", app.volume, kit.Slider { max: 1.0, step: 0.01, default: .Some(1.0) }) { x => Msg.Volume(x) }
kit.checkbox(mut v, "snap", "Snap to pixels", app.snap, kit.Checkbox {}, Msg.ToggleSnap)
kit.toggle(mut v, "sound", app.sound, kit.Toggle { label: "Sound" }, Msg.ToggleSound)
```

The slider's message comes while it's dragged too; Escape sends the old value back. `kit.sliding(v, app.kit, "volume")`
says whether it's held, and `app.kit.any_sliding()` whether some slider is.

A row of a list to pick from, `on` the picked one and `lit` the one the keyboard is at:

```blood
kit.option(mut v, "inter", "Inter", kit.Choice { on: true, hint: "Variable" }, Msg.Pick(3))
```

## Scrolling

```blood
kit.scroll(mut v, app.kit, "pages", ui.Box { w: .Fill, h: .Fill, pad: ui.Insets.all(8.0) }) { mut v => .. }
```

A column with Designobo's scrollbar. Its name is unique in the window: `app.kit.scroll_y("pages")` says how far
down it is, `scroll_rect` where it is, `scroll_to("pages", y)` moves it, and `reveal("pages", y, h)` moves it as little
as it takes to show that part.

Long lists make only the rows near what's seen. The rows go by the name of the area they're in:

```blood
kit.scroll(mut v, app.kit, "files", ui.Box { h: .Fill }) { mut v =>
    kit.rows(mut v, app.kit, "files", kit.Rows { count: app.files.len(), height: 32.0 }) { mut v, i => file_row(app, mut v, i) }
}
```

`kit.tall_rows(mut v, app.kit, "files", tops)` is for rows of different heights: row `i` goes from `tops[i]` to `tops[i + 1]`.

## Dragging

A list put in another order by dragging, and what follows the pointer meanwhile. The message says which item
moved and the place it has afterwards: `let x = list.remove(from) ?? ..`, then `list.insert(to, x) ?? {}`.

```blood
kit.reorder(mut v, app.kit, "pages", kit.Order { gap: 2.0 }, app.pages.len(), { from, to => Msg.MovePage { from, to } }) { mut v, i => page_row(app, mut v, i) }

// Straight inside root:
kit.drag_preview(mut v, app.kit, "pages", kit.Preview {}) { mut v, i => page_row(app, mut v, i) }
```

`cols` makes it a grid, `free` lets the preview leave the list, `slot` draws a dashed outline where it would go.

Dragging something onto something else:

```blood
v.row("file", ui.Box { h: .Hug }) { mut v => .. }
kit.draggable(mut v, "file", i)                          // right after the box
v.row("folder", ui.Box { h: .Hug, style: if app.kit.drag_over(id) { lit } else { plain } }) { mut v => .. }
kit.drops(mut v, app.kit, "file") { i => Msg.Put(i) }    // right after the box; id is v.scope_id().child("folder")
```

`app.kit.dragged("file")` is the item being dragged, if any. Escape gives up.

## Toasts and spinners

```blood
app.kit.say("Copied to the clipboard")          // from `on`
kit.spinner(mut v, app.kit, 14.0, theme.ACCENT)
```

## Boxes the app draws

A box that shows a texture drawn with the app's own renderer, stretched to the box:

```blood
kit.host(mut v, "graph", ui.Box { w: .Fill, h: .Fixed { pt: 44.0 } }, app.graph)   // a ui.ImageId
```

After `after_step`, `app.kit.host_rect("graph")` is where it is in the window, in points: draw the texture for that
size times the window's scale, and give it to the shell (`shell.picture`), which answers the `ImageId`. The window
draws once more when the box moves or changes size. For plain shapes use a
`ui.Canvas` instead. A picture with round corners needs `radius` and `clip_children: true` in the box's style.

## Menus

```blood
kit.menu_button(mut v, "more", "More", kit.Button { chevron: true }, "more")
kit.menu_icon_button(mut v, "add", .Plus, kit.IconButton { tip: "Add" }, "add")
kit.context_menu(mut v, "layer")      // right after a box: a right click on it opens the menu there

// Straight inside root:
kit.menu(mut v, app.kit, "more", kit.MenuBox { align: .End }) { mut m =>
    m.label("Layer")
    m.item("Rename", kit.Item { icon: .Pencil, shortcut: "⌘R" }, Msg.StartRename)
    m.item("Snap", kit.Item { checked: .Some(app.snap) }, Msg.Snap)
    m.separator()
    m.sub("Export", kit.Item { icon: .Download }) { mut m => m.item("PNG", kit.Item {}, Msg.Png) }
    m.item("Delete", kit.Item { icon: .Trash, danger: true }, Msg.Delete)
}
```

## Popovers

```blood
kit.popover(mut v, app.kit, "share", kit.Popover { width: .Fixed { pt: 280.0 } }) { mut v => .. }
```

`menu_button`, `menu_icon_button` and `kit.opens(mut v, "share")` after any box open it; from code,
`app.kit.open("share", rect)` and `app.kit.close("share")`.

## Dialogs

```blood
if app.asking {
    kit.dialog(mut v, "delete", kit.Dialog { title: "Delete project?", text: "You can't undo it." }, Msg.Cancel) { mut v => .. }
}
```

## Clicks

`v.on_click(msg)` after a box, from `ui`; `kit.on_right_click` and `kit.on_double_click` too. For more than
one of the two on the same box use `kit.presses(mut v, kit.Presses<Msg> { menu: "layer", double: .Some(Msg.Rename) })`.

A layer of your own over the page, such as a tool's hints: `kit.layer`, straight inside root.

## Fonts

`kit.fonts(mut window, bytes)` puts Funnel Display in the slots the kit uses: `ui.FACE_USER + 0..4`, one per
`look.Weight`. With the shell, `shell.font_face(kit.face(.Semibold), font, 600.0)` does the same.

## Checking the looks

`gallery` draws a scene of widgets with the kit in a hidden window, to a picture and a list of boxes. From the
repo's root:

```sh
blood build kit/gallery -o build/gallery
nu tools/gpu-slot.nu build/gallery menu /tmp/kit
```

The scenes: buttons text icons field input area areas choice ring check switch list drag grid menu submenu popover
tip focus dialog, and only in the gallery slide and host.
