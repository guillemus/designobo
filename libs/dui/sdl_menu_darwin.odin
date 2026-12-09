#+build !js
#+private
package dui

import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import "core:unicode/utf8"
import sdl "libs/sdl3"
import AK "vendor:darwin/AppKit"

@(private = "file")
picked: int = -1

@(private = "file")
target_cls: objc.Class

@(private = "file")
on_pick :: proc "c" (self: NS.id, cmd: NS.SEL, sender: ^AK.MenuItem) {
	picked = int(sender->tag())
}

@(private = "file")
target_class :: proc() -> objc.Class {
	if target_cls != nil do return target_cls

	ns_object := objc.objc_lookUpClass("NSObject")
	class := objc.objc_allocateClassPair(ns_object, "DuiMenuTarget", 0)
	objc.class_addMethod(
		class,
		objc.sel_registerName("duiPick:"),
		objc.IMP(rawptr(on_pick)),
		"v@:@",
	)
	objc.objc_registerClassPair(class)

	target_cls = class
	return class
}

@(private = "file")
ns_str :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

@(private = "file")
key_equivalent :: proc(shortcut: string) -> (key: string, mods: AK.EventModifierFlags, ok: bool) {
	rest := shortcut
	for len(rest) > 0 {
		r, rune_size := utf8.decode_rune(rest)
		switch r {
		case '⌘':
			mods += {.Command}
		case '⇧':
			mods += {.Shift}
		case '⌥':
			mods += {.Option}
		case '⌃':
			mods += {.Control}
		case:
			if utf8.rune_count(rest) != 1 do return "", {}, false

			return strings.to_lower(rest, context.temp_allocator), mods, mods != {}
		}
		rest = rest[rune_size:]
	}
	return "", {}, false
}

@(private = "file")
new_menu :: proc() -> ^AK.Menu {
	ns_menu := AK.Menu.alloc()->initWithTitle(ns_str(""))->autorelease()
	ns_menu->setAutoenablesItems(false)
	return ns_menu
}

menu_popup :: proc(win: ^Window, menu: ^Native_Menu) -> Id {
	props := sdl.GetWindowProperties(win.window)
	window_pointer := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	window := (^AK.Window)(window_pointer)
	if window == nil || len(menu.items) == 0 {
		return 0
	}

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	target := (^NS.Object)(objc.class_createInstance(target_class(), 0))
	defer target->release()
	action := objc.sel_registerName("duiPick:")

	root := new_menu()
	stack := make([dynamic]^AK.Menu, 0, 4, context.temp_allocator)
	append(&stack, root)

	for menu_item, item_idx in menu.items {
		current_menu := stack[len(stack) - 1]
		switch menu_item.kind {
		case .Separator:
			current_menu->addItem(AK.MenuItem.separatorItem())

		case .Label:
			ns_item := AK.MenuItem.alloc()->initWithTitle(ns_str(menu_item.label), nil, ns_str(""))->autorelease(
				
			)
			ns_item->setEnabled(false)
			current_menu->addItem(ns_item)

		case .Item, .Submenu:
			key, mods, has_key := key_equivalent(menu_item.shortcut)
			key_text := ""
			if has_key {
				key_text = key
			}

			title := ns_str(menu_item.label)
			ns_item := AK.MenuItem.alloc()->initWithTitle(title, nil, ns_str(key_text))->autorelease(
				
			)
			if has_key {
				ns_item->setKeyEquivalentModifierMask(mods)
			}
			ns_item->setEnabled(!menu_item.disabled)
			if menu_item.checked {
				ns_item->setState(1)
			}
			current_menu->addItem(ns_item)

			if menu_item.kind == .Item {
				ns_item->setTag(NS.Integer(item_idx))
				ns_item->setTarget(target)
				ns_item->setAction(action)
			} else {
				submenu := new_menu()
				submenu->setTitle(ns_str(menu_item.label))
				ns_item->setSubmenu(submenu)
				append(&stack, submenu)
			}

		case .Submenu_End:
			if len(stack) > 1 {
				pop(&stack)
			}
		}
	}

	view := window->contentView()
	point := menu.point
	if !view->isFlipped() {
		point.y = f32(view->bounds().size.height) - point.y
	}

	picked = -1
	root->popUpMenuPositioningItem(nil, {NS.Float(point.x), NS.Float(point.y)}, view)
	resync_modifiers(window)
	if picked < 0 || picked >= len(menu.items) {
		return 0
	}
	return menu.items[picked].id
}

// The menu's loop eats modifier releases (the ctrl of a ctrl+click), so SDL would keep ctrl held
// and turn every later click into a right-click. A flagsChanged with the real state makes SDL
// release whatever went up.
@(private = "file")
resync_modifiers :: proc(window: ^AK.Window) {
	empty := ns_str("")
	flags := AK.Event.modifierFlagsStatic()
	event := AK.Event.keyEventWithType(
		.FlagsChanged,
		{},
		flags,
		0,
		window->windowNumber(),
		nil,
		empty,
		empty,
		false,
		0,
	)
	if event != nil do AK.Application_sharedApplication()->postEvent(event, true)
}

menu_popup_reset :: proc() {
	picked = -1
}
