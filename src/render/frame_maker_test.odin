package renderer

import "app:design"
import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

@(private = "file")
STRESS_MAKERS :: 6

@(private = "file")
STRESS_ROUNDS :: #config(STRESS_ROUNDS, 2)

// Screens of each round that need fonts nobody asked for yet, besides the designs.
@(private = "file")
STRESS_FRESH :: 6

@(private = "file")
STRESS_FAMILY :: "Stress"

@(private = "file")
STRESS_FONTS := [4][]u8 {
	#load("../../assets/fonts/InterVariable.ttf"),
	#load("../../assets/fonts/InterVariable-Italic.ttf"),
	#load("../../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../../assets/fonts/FunnelDisplay-Variable.ttf"),
}

@(private = "file")
STRESS_DESIGNS := #load_directory("../../tests/bench/designs")

// Lists wrap by the width of their markers, which each thread measures for itself.
@(private = "file")
STRESS_LIST ::
	`<div style="width: 420px">
	<p data-lists style="font: 400 28px/1.5 Inter; white-space: pre-wrap">Shopping<br>` +
	`•  Milk from the corner shop, the small bottle with the blue lid<br>` +
	`10. Batteries for the remote control, the thin ones and not the thick ones<br>` +
	`1000. Two lemons and a bunch of parsley for the fish on Friday night</p>
</div>`

@(private = "file")
Stress_Job :: struct {
	stored: design.Stored_Frame,
	idx:    int,
	arena:  virtual.Arena,
	made:   Made_Frame,
	parsed: bool,
}

@(private = "file")
Stress :: struct {
	mutex:    sync.Mutex,
	work:     sync.Cond,
	finished: sync.Cond,
	pending:  [dynamic]^Stress_Job,
	done:     [dynamic]^Stress_Job,
	stop:     bool,
	// Only the main thread's: the monospace family is being fetched.
	away:     bool,
}

@(private = "file")
stress: Stress

@(private = "file")
stress_maker :: proc() {
	frame_maker_open()
	design.memo_open()
	defer design.memo_close()

	for {
		sync.lock(&stress.mutex)
		for len(stress.pending) == 0 && !stress.stop {
			sync.cond_wait(&stress.work, &stress.mutex)
		}
		if stress.stop {
			sync.unlock(&stress.mutex)
			return
		}
		job := pop_front(&stress.pending)
		sync.unlock(&stress.mutex)

		if job.parsed {
			frame_make_again(&job.made)
		} else {
			context.allocator = virtual.arena_allocator(&job.arena)
			job.made = frame_make_from(stress_document(job.stored), context.allocator)
			job.parsed = true
		}

		sync.lock(&stress.mutex)
		append(&stress.done, job)
		sync.cond_signal(&stress.finished)
		sync.unlock(&stress.mutex)

		free_all(context.temp_allocator)
	}
}

@(private = "file")
stress_document :: proc(stored: design.Stored_Frame) -> design.Document {
	library := new(design.Library, context.temp_allocator)
	doc, err := design.load_stored(stored, library)
	fmt.assertf(err == "", "a stress design doesn't load: %s", err)

	return design.expand_frame(doc, library)
}

@(private = "file")
stress_stored :: proc(html: string) -> design.Stored_Frame {
	styles := make(design.Styles)
	styles["width"] = "1200px"
	styles["height"] = "900px"
	doc, _, new_err := design.new_document(1, "Frame", styles)
	fmt.assertf(new_err == "", "no document: %s", new_err)

	into := design.Into {
		parent_id = doc.root.id,
	}
	written, _, write_err := design.insert_html(doc, into, html, nil)
	fmt.assertf(write_err == "", "a stress design doesn't parse: %s", write_err)

	stored, store_err := design.store_frame(written, nil)
	fmt.assertf(store_err == "", "a stress design doesn't store: %s", store_err)
	return stored
}

// A screen of text in families no other screen has, with scripts that fall back to more of them.
@(private = "file")
stress_fresh :: proc(round, nth: int) -> design.Stored_Frame {
	html := strings.builder_make()
	for line in 0 ..< 12 {
		fmt.sbprintf(
			&html,
			`<p style="font: %d %dpx '%s %d %d'">Round %d, screen %d: 日本語 العربية שלום ไทย 👩‍👩‍👧 fi %d</p>`,
			100 + line % 9 * 100,
			12 + line,
			STRESS_FAMILY,
			round,
			nth,
			round,
			nth,
			line,
		)
	}
	return stress_stored(strings.to_string(html))
}

@(private = "file")
stress_family_source :: proc(
	family: string,
	weight: i32,
	italic: bool,
) -> (
	key: string,
	synth_italic: bool,
	ok: bool,
	loading: bool,
) {
	if family == "Noto Sans Mono" {
		return "mono", italic, true, stress.away
	}
	if strings.has_prefix(family, STRESS_FAMILY) do return "fresh", italic, true, false

	return "", false, false, false
}

// stress_fonts_change does one of the things that change the fonts under the makers.
@(private = "file")
stress_fonts_change :: proc(step: int) {
	switch step % 6 {
	case 0:
		stress.away = true
		font_family_gone("Noto Sans Mono")
	case 3:
		stress.away = false
		font_family_arrived("Noto Sans Mono")
	}
	host_poll()
}

@(private = "file")
frames_differ :: proc(got, want: ^Frame) -> string {
	if len(got.nodes) != len(want.nodes) do return "the number of nodes"
	if len(got.glyphs) != len(want.glyphs) do return "the number of glyphs"
	if len(got.lines) != len(want.lines) do return "the number of lines"
	if got.text_pending != want.text_pending do return "whether text waits for a font"

	for &node, i in got.nodes {
		other := &want.nodes[i]
		if node.x != other.x || node.y != other.y do return "where a node is"
		if node.w != other.w || node.h != other.h do return "a node's size"
		if node.parent != other.parent || node.end != other.end do return "the tree"
	}
	for glyph, i in got.glyphs {
		if glyph != want.glyphs[i] do return "a glyph"
	}
	for line, i in got.lines {
		if line != want.lines[i] do return "a line"
	}

	return ""
}

@(test)
makers_lay_out_like_the_main_thread :: proc(t: ^testing.T) {
	test_context := context
	context.allocator = runtime.heap_allocator()

	host_init(&own_gpu, STRESS_FONTS[:], alone = true)
	host.font_resolve = families_resolve
	family_source = stress_family_source
	host.font_bytes = proc(key: string) -> []u8 {
		return STRESS_FONTS[FONT_FUNNEL]
	}
	testing.expect(t, renderer_init(1200, 900, 2))

	designs: [dynamic]design.Stored_Frame
	for file in STRESS_DESIGNS {
		append(&designs, stress_stored(string(file.data)))
	}
	append(&designs, stress_stored(STRESS_LIST))

	makers: [STRESS_MAKERS]^thread.Thread
	for &maker in makers {
		maker = thread.create_and_start(stress_maker, runtime.default_context())
	}

	laid_out := 0
	step := 0
	for round in 0 ..< STRESS_ROUNDS {
		jobs: [dynamic]^Stress_Job
		for stored in designs {
			append(&jobs, new_clone(Stress_Job{stored = stored, idx = len(jobs)}))
		}
		for nth in 0 ..< STRESS_FRESH {
			fresh := stress_fresh(round, nth)
			append(&jobs, new_clone(Stress_Job{stored = fresh, idx = len(jobs)}))
		}

		sync.lock(&stress.mutex)
		append(&stress.pending, ..jobs[:])
		sync.cond_broadcast(&stress.work)
		sync.unlock(&stress.mutex)

		for left := len(jobs); left > 0; {
			stress_fonts_change(step)
			step += 1

			sync.lock(&stress.mutex)
			for len(stress.done) == 0 {
				sync.cond_wait(&stress.finished, &stress.mutex)
			}
			job := pop_front(&stress.done)
			sync.unlock(&stress.mutex)

			if made_wants_maker(&job.made) {
				sync.lock(&stress.mutex)
				append(&stress.pending, job)
				sync.cond_signal(&stress.work)
				sync.unlock(&stress.mutex)
				continue
			}

			left -= 1
			if job.made.laid_out && job.made.fonts_gen == fonts_gen do laid_out += 1

			made_root := Frame_Root {
				id = fmt.tprintf("made-%d", job.idx),
			}
			made_slot := put_made(&job.made, made_root)
			layout_one(made_slot)

			own_root := Frame_Root {
				id = fmt.tprintf("own-%d", job.idx),
			}
			own_slot := put_frame(stress_document(job.stored), own_root)
			layout_one(own_slot)

			difference := frames_differ(&state.frames[made_slot], &state.frames[own_slot])
			testing.expectf(
				t,
				difference == "",
				"round %d, screen %d: a maker got %s wrong",
				round,
				job.idx,
				difference,
			)
			virtual.arena_destroy(&job.arena)
			free_all(context.temp_allocator)
		}
	}

	sync.lock(&stress.mutex)
	stress.stop = true
	sync.cond_broadcast(&stress.work)
	sync.unlock(&stress.mutex)
	for maker in makers {
		thread.destroy(maker)
	}

	context = test_context
	total := STRESS_ROUNDS * (len(designs) + STRESS_FRESH)
	testing.expectf(
		t,
		laid_out * 4 > total,
		"makers laid out only %d of %d screens, so this tested little",
		laid_out,
		total,
	)
}

@(test)
rules_tell_threads_apart :: proc(t: ^testing.T) {
	Seen :: struct {
		main, reads, shaping:         bool,
		reads_held, shaping_unlocked: bool,
		shaping_held:                 bool,
	}

	threads_init()
	testing.expect(t, main_rule_holds())
	testing.expect(t, fonts_rule_holds())
	testing.expect(t, !shaping_rule_holds())

	shaping_begin()
	testing.expect(t, shaping_rule_holds())
	shaping_end()

	seen: Seen
	other := thread.create_and_start_with_poly_data(&seen, proc(seen: ^Seen) {
		seen.main = main_rule_holds()
		seen.reads = fonts_rule_holds()

		frame_maker_open()
		fonts_read_begin()
		seen.reads_held = fonts_rule_holds()
		seen.shaping_unlocked = shaping_rule_holds()

		shaping_begin()
		seen.shaping_held = shaping_rule_holds()
		shaping_end()
		fonts_read_end()
		seen.shaping = shaping_rule_holds()
	})
	thread.destroy(other)

	testing.expect(t, !seen.main && !seen.reads && !seen.shaping)
	testing.expect(t, seen.reads_held && !seen.shaping_unlocked && seen.shaping_held)
}
