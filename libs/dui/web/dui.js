"use strict";

(function () {
	const KEYS = [
		"", "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t",
		"u", "v", "w", "x", "y", "z", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "Enter", "Escape", "Tab",
		"Backspace", "Delete", " ", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End", "PageUp",
		"PageDown", "F10", ",", ".", "/", "-", "=", "ContextMenu", "Insert",
	];
	const KEY_INDEX = new Map(KEYS.map((name, i) => [name, i]));
	const CODE_INDEX = new Map([
		["Comma", KEY_INDEX.get(",")], ["Period", KEY_INDEX.get(".")], ["Slash", KEY_INDEX.get("/")],
		["Minus", KEY_INDEX.get("-")], ["Equal", KEY_INDEX.get("=")], ["Space", KEY_INDEX.get(" ")],
		["NumpadEnter", KEY_INDEX.get("Enter")],
	]);
	const KEY_V = KEY_INDEX.get("v");
	const CURSORS = ["default", "pointer", "text", "grab", "grabbing", "move", "ew-resize", "ns-resize", "not-allowed", "crosshair", "nwse-resize", "nesw-resize"];
	const MOD_SHIFT = 1, MOD_CTRL = 2, MOD_ALT = 4, MOD_CMD = 8;
	const SHADOW_OFFSET = 100000;
	const RUN_LIMIT = 24;
	const CURSOR_TEXT = 2;
	const TAP_SLOP = 8;
	const LONG_PRESS_MS = 500;
	const MOMENTUM_DECAY = 0.004;
	const MOMENTUM_MIN = 20;
	const SENTINEL = " ";

	const isMac = /mac|iphone|ipad/i.test(navigator.userAgentData?.platform || navigator.platform || "");
	const isWindows = /win/i.test(navigator.userAgentData?.platform || navigator.platform || "");

	function keyOf(e) {
		if (e.code.startsWith("Key") && e.code.length === 4) return KEY_INDEX.get(e.code[3].toLowerCase());
		if (e.code.startsWith("Digit") && e.code.length === 6) return KEY_INDEX.get(e.code[5]);
		return CODE_INDEX.get(e.code) ?? KEY_INDEX.get(e.key) ?? 0;
	}

	function modsOf(e) {
		return (e.shiftKey ? MOD_SHIFT : 0) | (e.ctrlKey ? MOD_CTRL : 0) | (e.altKey ? MOD_ALT : 0) | (e.metaKey ? MOD_CMD : 0);
	}

	function utf8Length(s) {
		let n = 0;
		for (let i = 0; i < s.length; i++) {
			const c = s.charCodeAt(i);
			if (c < 0x80) n += 1;
			else if (c < 0x800) n += 2;
			else if (c >= 0xd800 && c < 0xdc00) { n += 4; i++; }
			else n += 3;
		}
		return n;
	}

	async function start({ wasm, canvas, input }) {
		const wmi = new odin.WasmMemoryInterface();
		wmi.setIntSize(4);
		const decoder = new TextDecoder();
		const encoder = new TextEncoder();
		const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });
		const measure = new OffscreenCanvas(1, 1).getContext("2d");
		const main = canvas.getContext("2d");

		const fonts = [];
		const fontLoads = [];
		const families = new Map();
		const fontCss = new Map();
		const metrics = new Map();
		const colors = new Map();
		const images = new Map();
		const svgs = new Map();
		const svgLatest = new Map();

		let exports = null;
		let dpr = window.devicePixelRatio || 1;
		let width = 0, height = 0;
		let ctx = main;
		let clip = null;
		let font = "";
		let groups = [];
		const groupCanvases = [];
		let clipboard = "";
		let cursor = 0;
		let imeActive = false;
		let keyboard = false;
		let touchMode = false;

		const str = (ptr, len) => decoder.decode(new Uint8Array(wmi.memory.buffer, ptr, len));

		function cssOf(index, size) {
			const key = index * 4096 + Math.round(size * 16);
			let css = fontCss.get(key);
			if (css === undefined) {
				const f = fonts[index] || fonts[0];
				css = `${f.italic ? "italic " : ""}${f.weight} ${size}px ${f.family}`;
				fontCss.set(key, css);
			}
			return css;
		}

		function metricsOf(css) {
			let m = metrics.get(css);
			if (m === undefined) {
				measure.font = css;
				const t = measure.measureText("Hg");
				m = [t.fontBoundingBoxAscent, t.fontBoundingBoxDescent];
				metrics.set(css, m);
			}
			return m;
		}

		function color(c) {
			let css = colors.get(c);
			if (css === undefined) {
				css = `rgba(${c >>> 24},${(c >>> 16) & 255},${(c >>> 8) & 255},${(c & 255) / 255})`;
				colors.set(c, css);
			}
			return css;
		}

		function writeInput(s) {
			const bytes = encoder.encode(s).subarray(0, 64 << 10);
			new Uint8Array(wmi.memory.buffer, exports.dui_input_buffer(), bytes.length).set(bytes);
			return bytes.length;
		}

		function applyClip(c) {
			if (clip) {
				c.beginPath();
				c.roundRect(clip[0], clip[1], clip[2], clip[3], clip[4]);
				c.clip();
			}
		}

		function imageOf(src) {
			let entry = images.get(src);
			if (entry === undefined) {
				const img = new Image();
				entry = { img, state: 0, w: 0, h: 0 };
				images.set(src, entry);
				img.onload = () => {
					entry.state = 1;
					entry.w = img.naturalWidth;
					entry.h = img.naturalHeight;
					schedule();
				};
				img.onerror = () => {
					entry.state = 2;
					schedule();
				};
				img.src = src;
			}
			return entry;
		}

		function svgOf(markup, c) {
			const key = c + "|" + markup;
			let entry = svgs.get(key);
			if (entry === undefined) {
				const img = new Image();
				entry = { img, ready: false };
				svgs.set(key, entry);
				if (svgs.size > 1024) svgs.delete(svgs.keys().next().value);
				img.onload = () => {
					entry.ready = true;
					svgLatest.set(markup, entry);
					exports.dui_invalidate();
					schedule();
				};
				let text = markup.replace(/currentColor/gi, color(c));
				if (!/xmlns\s*=/.test(text)) text = text.replace("<svg", '<svg xmlns="http://www.w3.org/2000/svg"');
				img.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(text);
			}
			return entry.ready ? entry : svgLatest.get(markup);
		}

		function roundRect(c, x, y, w, h, r) {
			c.beginPath();
			if (r > 0) c.roundRect(x, y, w, h, r);
			else c.rect(x, y, w, h);
		}

		const env = {
			web_add_font(index, urlPtr, urlLen, famPtr, famLen, weight, italic) {
				const url = str(urlPtr, urlLen);
				const fallback = str(famPtr, famLen);
				let family = fallback;
				if (url) {
					let name = families.get(url);
					if (!name) {
						name = `dui${families.size}`;
						families.set(url, name);
						const face = new FontFace(name, `url(${url})`);
						document.fonts.add(face);
						fontLoads.push(face.load().catch((err) => console.warn("font", url, err)));
					}
					family = `"${name}", ${fallback}`;
				}
				fonts[index] = { family, weight, italic: !!italic };
			},
			web_set_title(ptr, len) {
				document.title = str(ptr, len);
			},
			web_platform() {
				return isMac ? 0 : isWindows ? 1 : 2;
			},
			web_now() {
				return performance.now();
			},
			web_shape(fontIndex, size, ptr, len, rtl, clustersPtr, metricsPtr) {
				const css = cssOf(fontIndex, size);
				const [ascent, descent] = metricsOf(css);
				const text = str(ptr, len);
				measure.font = css;
				measure.direction = rtl ? "rtl" : "ltr";
				const xs = [];
				const offsets = [];
				let byte = 0, runStart = 0, runX = 0, runCount = 0;
				for (const { segment, index } of segmenter.segment(text)) {
					if (runCount >= RUN_LIMIT) {
						runX += measure.measureText(text.slice(runStart, index)).width;
						runStart = index;
						runCount = 0;
					}
					xs.push(index === runStart ? runX : runX + measure.measureText(text.slice(runStart, index)).width);
					offsets.push(byte);
					byte += utf8Length(segment);
					runCount++;
					if (segment === " " || segment === "\t") {
						const end = index + segment.length;
						runX += measure.measureText(text.slice(runStart, end)).width;
						runStart = end;
						runCount = 0;
					}
				}
				const total = runStart < text.length ? runX + measure.measureText(text.slice(runStart)).width : runX;
				const dv = new DataView(wmi.memory.buffer);
				for (let i = 0; i < xs.length; i++) {
					const at = clustersPtr + i * 12;
					const next = i + 1 < xs.length ? xs[i + 1] : total;
					dv.setInt32(at, offsets[i], true);
					dv.setFloat32(at + 4, xs[i], true);
					dv.setFloat32(at + 8, Math.max(next - xs[i], 0), true);
				}
				dv.setFloat32(metricsPtr, total, true);
				dv.setFloat32(metricsPtr + 4, ascent, true);
				dv.setFloat32(metricsPtr + 8, descent, true);
				return xs.length;
			},
			web_clipboard_set(ptr, len) {
				clipboard = str(ptr, len);
				navigator.clipboard?.writeText(clipboard).catch(() => {});
			},
			web_clipboard_get(ptr, cap) {
				const bytes = encoder.encode(clipboard).subarray(0, cap);
				new Uint8Array(wmi.memory.buffer, ptr, bytes.length).set(bytes);
				return bytes.length;
			},
			web_begin(r, g, b) {
				ctx = main;
				groups = [];
				clip = null;
				font = "";
				ctx.setTransform(1, 0, 0, 1, 0, 0);
				ctx.fillStyle = `rgb(${r},${g},${b})`;
				ctx.fillRect(0, 0, canvas.width, canvas.height);
				ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
				ctx.save();
			},
			web_rect(x, y, w, h, r, fill, border, bw) {
				if (w <= 0 || h <= 0) return;
				r = Math.min(Math.max(r, 0), Math.min(w, h) / 2);
				if (fill & 255) {
					ctx.fillStyle = color(fill);
					roundRect(ctx, x, y, w, h, r);
					ctx.fill();
				}
				if (border & 255 && bw > 0) {
					if (bw * 2 >= Math.min(w, h)) {
						ctx.fillStyle = color(border);
						roundRect(ctx, x, y, w, h, r);
						ctx.fill();
						return;
					}
					ctx.strokeStyle = color(border);
					ctx.lineWidth = bw;
					roundRect(ctx, x + bw / 2, y + bw / 2, w - bw, h - bw, Math.max(r - bw / 2, 0));
					ctx.stroke();
				}
			},
			web_shadow(x, y, w, h, r, blur, c) {
				if (w <= 0 || h <= 0 || !(c & 255)) return;
				ctx.shadowColor = color(c);
				ctx.shadowBlur = blur * dpr;
				ctx.shadowOffsetX = SHADOW_OFFSET * dpr;
				ctx.fillStyle = "#000";
				roundRect(ctx, x - SHADOW_OFFSET, y, w, h, Math.min(Math.max(r, 0), Math.min(w, h) / 2));
				ctx.fill();
				ctx.shadowColor = "transparent";
				ctx.shadowBlur = 0;
				ctx.shadowOffsetX = 0;
			},
			web_line(ax, ay, bx, by, w, c) {
				const dx = bx - ax, dy = by - ay;
				const len = Math.hypot(dx, dy);
				if (len < 0.001) return;
				const ext = (w * 0.35) / len;
				ctx.strokeStyle = color(c);
				ctx.lineWidth = w;
				ctx.lineCap = "butt";
				ctx.beginPath();
				ctx.moveTo(ax - dx * ext, ay - dy * ext);
				ctx.lineTo(bx + dx * ext, by + dy * ext);
				ctx.stroke();
			},
			web_text(fontIndex, size, x, y, c, ptr, len, rtl) {
				const css = cssOf(fontIndex, size);
				if (css !== font) {
					ctx.font = css;
					font = css;
				}
				ctx.fillStyle = color(c);
				if (!rtl) {
					ctx.fillText(str(ptr, len), x, y + metricsOf(css)[0]);
					return;
				}
				ctx.direction = "rtl";
				ctx.textAlign = "left";
				ctx.fillText(str(ptr, len), x, y + metricsOf(css)[0]);
				ctx.direction = "ltr";
				ctx.textAlign = "start";
			},
			web_clip(x, y, w, h, topLeft, topRight, bottomRight, bottomLeft) {
				if (w < 0) {
					clip = null;
				} else {
					const x0 = Math.floor(x * dpr) / dpr, y0 = Math.floor(y * dpr) / dpr;
					const x1 = Math.ceil((x + w) * dpr) / dpr, y1 = Math.ceil((y + h) * dpr) / dpr;
					clip = [x0, y0, Math.max(x1 - x0, 0), Math.max(y1 - y0, 0), [topLeft, topRight, bottomRight, bottomLeft]];
				}
				ctx.restore();
				ctx.save();
				applyClip(ctx);
				font = "";
			},
			web_group_begin(opacity) {
				const depth = groups.length;
				let g = groupCanvases[depth];
				if (!g) {
					g = new OffscreenCanvas(canvas.width, canvas.height);
					groupCanvases[depth] = g;
				}
				if (g.width !== canvas.width || g.height !== canvas.height) {
					g.width = canvas.width;
					g.height = canvas.height;
				}
				const gctx = g.getContext("2d");
				gctx.setTransform(1, 0, 0, 1, 0, 0);
				gctx.clearRect(0, 0, g.width, g.height);
				gctx.setTransform(dpr, 0, 0, dpr, 0, 0);
				gctx.save();
				applyClip(gctx);
				groups.push({ canvas: g, ctx: gctx, opacity });
				ctx = gctx;
				font = "";
			},
			web_group_end() {
				const g = groups.pop();
				if (!g) return;
				g.ctx.restore();
				ctx = groups.length ? groups[groups.length - 1].ctx : main;
				ctx.restore();
				ctx.save();
				ctx.globalAlpha = g.opacity;
				ctx.drawImage(g.canvas, 0, 0, width, height);
				ctx.restore();
				ctx.save();
				applyClip(ctx);
				font = "";
			},
			web_end() {
				while (groups.length) env.web_group_end();
				ctx.restore();
			},
			web_cursor(i) {
				cursor = i;
				canvas.style.cursor = CURSORS[i] || "default";
			},
			web_ime(active, x, y, w, h) {
				imeActive = !!active;
				if (!active) {
					if (touchMode && keyboard) hideKeyboard();
					return;
				}
				const top = window.visualViewport?.offsetTop || 0;
				input.style.left = `${x}px`;
				input.style.top = `${y + top}px`;
				input.style.height = `${Math.max(h, 1)}px`;
			},
			web_image_info(ptr, len, outPtr) {
				const entry = imageOf(str(ptr, len));
				const dv = new DataView(wmi.memory.buffer);
				dv.setFloat32(outPtr, entry.state, true);
				dv.setFloat32(outPtr + 4, entry.w, true);
				dv.setFloat32(outPtr + 8, entry.h, true);
			},
			web_image(ptr, len, x, y, w, h, u, v, uw, vh, r, opacity) {
				if (w <= 0 || h <= 0 || opacity <= 0) return;
				const entry = imageOf(str(ptr, len));
				if (entry.state !== 1 || !entry.w || !entry.h) return;
				const sw = uw * entry.w, sh = vh * entry.h;
				if (sw <= 0 || sh <= 0) return;
				ctx.save();
				if (r > 0) {
					roundRect(ctx, x, y, w, h, Math.min(r, Math.min(w, h) / 2));
					ctx.clip();
				}
				ctx.globalAlpha = opacity;
				ctx.drawImage(entry.img, u * entry.w, v * entry.h, sw, sh, x, y, w, h);
				ctx.restore();
			},
			web_svg(ptr, len, x, y, w, h, c, opacity) {
				if (w <= 0 || h <= 0 || opacity <= 0) return;
				const entry = svgOf(str(ptr, len), c);
				if (!entry) return;
				ctx.save();
				ctx.globalAlpha = opacity;
				ctx.drawImage(entry.img, x, y, w, h);
				ctx.restore();
			},
			web_wake() {
				schedule();
			},
		};

		const imports = odin.setupDefaultImports(wmi, null, null);
		imports.dui_web = env;
		const source = await WebAssembly.instantiateStreaming(fetch(wasm), imports);
		exports = source.instance.exports;
		wmi.setExports(exports);
		wmi.setMemory(exports.memory);
		exports._start();
		await Promise.all(fontLoads);

		let rafPending = false;
		let timer = 0;

		function frame() {
			if (timer) {
				clearTimeout(timer);
				timer = 0;
			}
			const next = exports.dui_frame();
			if (next === 0) schedule();
			else if (next > 0) timer = setTimeout(schedule, next);
		}

		function tick() {
			rafPending = false;
			frame();
		}

		function schedule() {
			if (!rafPending) {
				rafPending = true;
				requestAnimationFrame(tick);
			}
		}

		const darkQuery = matchMedia("(prefers-color-scheme: dark)");
		const motionQuery = matchMedia("(prefers-reduced-motion: reduce)");
		function prefers() {
			exports.dui_prefers(darkQuery.matches, motionQuery.matches);
			exports.dui_invalidate();
			schedule();
		}
		prefers();
		darkQuery.addEventListener("change", prefers);
		motionQuery.addEventListener("change", prefers);

		function resetInput() {
			input.value = SENTINEL;
			input.setSelectionRange(SENTINEL.length, SENTINEL.length);
		}

		function showKeyboard() {
			keyboard = true;
			input.focus({ preventScroll: true });
			resetInput();
		}

		function hideKeyboard() {
			keyboard = false;
			input.blur();
		}

		function resize() {
			const vv = window.visualViewport;
			if (vv) {
				canvas.style.top = `${vv.offsetTop}px`;
				canvas.style.height = `${vv.height}px`;
			}
			const rect = canvas.getBoundingClientRect();
			const nextDpr = window.devicePixelRatio || 1;
			const changed = nextDpr !== dpr;
			dpr = nextDpr;
			width = rect.width;
			height = rect.height;
			canvas.width = Math.max(Math.round(width * dpr), 1);
			canvas.height = Math.max(Math.round(height * dpr), 1);
			if (changed) {
				fontCss.clear();
				metrics.clear();
			}
			exports.dui_resize(width, height, dpr);
			frame();
		}

		function pos(e) {
			const rect = canvas.getBoundingClientRect();
			return [e.clientX - rect.left, e.clientY - rect.top];
		}

		const BUTTONS = [0, 2, 1];
		let touch = null;
		let pinch = null;
		let momentum = 0;

		function stopMomentum() {
			if (momentum) cancelAnimationFrame(momentum);
			momentum = 0;
		}

		function startMomentum(x, y, vx, vy) {
			let last = performance.now();
			const step = (now) => {
				const dt = Math.min(now - last, 50);
				last = now;
				const decay = Math.exp(-MOMENTUM_DECAY * dt);
				vx *= decay;
				vy *= decay;
				if (Math.hypot(vx, vy) < MOMENTUM_MIN) {
					momentum = 0;
					return;
				}
				exports.dui_wheel((vx * dt) / 1000, (vy * dt) / 1000, x, y);
				frame();
				momentum = requestAnimationFrame(step);
			};
			momentum = requestAnimationFrame(step);
		}

		function tap(x, y, button) {
			exports.dui_pointer_move(x, y);
			frame();
			const overText = cursor === CURSOR_TEXT;
			exports.dui_pointer_button(button, true, x, y, 0);
			frame();
			exports.dui_pointer_button(button, false, x, y, 0);
			frame();
			if (button === 0) exports.dui_pointer_leave();
			frame();
			if (imeActive && overText) showKeyboard();
			else if (!imeActive && keyboard) hideKeyboard();
		}

		function touchDown(e) {
			stopMomentum();
			if (!keyboard && document.activeElement === input) input.blur();
			const [x, y] = pos(e);
			if (touch && touch.id !== e.pointerId) {
				if (pinch) return;
				clearTimeout(touch.timer);
				touch.pinch = true;
				pinch = { a: touch.id, b: e.pointerId, pts: { [touch.id]: [touch.x, touch.y], [e.pointerId]: [x, y] } };
				pinch.d = pinchDistance();
				pinch.mid = pinchMid();
				return;
			}
			touch = { id: e.pointerId, x0: x, y0: y, x, y, t: performance.now(), vx: 0, vy: 0, pan: false, long: false };
			const current = touch;
			touch.timer = setTimeout(() => {
				if (touch !== current || current.pan) return;
				current.long = true;
				tap(current.x, current.y, 1);
			}, LONG_PRESS_MS);
		}

		function pinchDistance() {
			const [a, b] = [pinch.pts[pinch.a], pinch.pts[pinch.b]];
			return Math.max(Math.hypot(a[0] - b[0], a[1] - b[1]), 1);
		}

		function pinchMid() {
			const [a, b] = [pinch.pts[pinch.a], pinch.pts[pinch.b]];
			return [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
		}

		function pinchMove(e) {
			pinch.pts[e.pointerId] = pos(e);
			const d = pinchDistance();
			const mid = pinchMid();
			exports.dui_wheel(mid[0] - pinch.mid[0], mid[1] - pinch.mid[1], mid[0], mid[1]);
			exports.dui_zoom(d / pinch.d, mid[0], mid[1]);
			pinch.d = d;
			pinch.mid = mid;
			schedule();
		}

		function touchMove(e) {
			if (pinch && pinch.pts[e.pointerId]) return pinchMove(e);
			if (!touch || touch.id !== e.pointerId || touch.pinch) return;
			const [x, y] = pos(e);
			const now = performance.now();
			const dx = x - touch.x, dy = y - touch.y;
			if (!touch.pan && Math.hypot(x - touch.x0, y - touch.y0) > TAP_SLOP && !touch.long) {
				touch.pan = true;
				clearTimeout(touch.timer);
			}
			if (touch.pan) {
				const dt = Math.max(now - touch.t, 1);
				touch.vx = 0.8 * ((dx * 1000) / dt) + 0.2 * touch.vx;
				touch.vy = 0.8 * ((dy * 1000) / dt) + 0.2 * touch.vy;
				exports.dui_wheel(dx, dy, touch.x0, touch.y0);
				schedule();
			}
			touch.x = x;
			touch.y = y;
			touch.t = now;
		}

		function touchUp(e) {
			if (pinch && pinch.pts[e.pointerId]) pinch = null;
			if (touch && touch.pinch && touch.id === e.pointerId) touch = null;
			if (!touch || touch.id !== e.pointerId) return;
			const t = touch;
			touch = null;
			clearTimeout(t.timer);
			if (t.long || t.pinch) return;
			if (t.pan) {
				if (performance.now() - t.t < 100) startMomentum(t.x0, t.y0, t.vx, t.vy);
				return;
			}
			tap(t.x, t.y, 0);
		}

		canvas.addEventListener("pointermove", (e) => {
			if (e.pointerType !== "mouse") return touchMove(e);
			const [x, y] = pos(e);
			exports.dui_pointer_move(x, y);
			schedule();
		});
		canvas.addEventListener("pointerdown", (e) => {
			if (e.button > 2) return;
			touchMode = e.pointerType !== "mouse";
			try { canvas.setPointerCapture(e.pointerId); } catch {}
			e.preventDefault();
			if (touchMode) return touchDown(e);
			const [x, y] = pos(e);
			exports.dui_pointer_move(x, y);
			exports.dui_pointer_button(BUTTONS[e.button], true, x, y, modsOf(e));
			input.focus({ preventScroll: true });
			frame();
		});
		canvas.addEventListener("pointerup", (e) => {
			if (e.button > 2) return;
			if (e.pointerType !== "mouse") return touchUp(e);
			const [x, y] = pos(e);
			exports.dui_pointer_button(BUTTONS[e.button], false, x, y, modsOf(e));
			frame();
		});
		canvas.addEventListener("pointercancel", (e) => {
			if (pinch && pinch.pts[e.pointerId]) pinch = null;
			if (touch && touch.id === e.pointerId) {
				clearTimeout(touch.timer);
				touch = null;
			}
		});
		canvas.addEventListener("pointerleave", (e) => {
			if (e.pointerType !== "mouse") return;
			exports.dui_pointer_leave();
			schedule();
		});
		canvas.addEventListener("mousedown", (e) => e.preventDefault());
		canvas.addEventListener("contextmenu", (e) => e.preventDefault());
		canvas.addEventListener(
			"wheel",
			(e) => {
				e.preventDefault();
				const scale = e.deltaMode === 1 ? 24 : e.deltaMode === 2 ? height : 1;
				const [x, y] = pos(e);
				if (e.ctrlKey) exports.dui_zoom(Math.exp(-e.deltaY * scale * 0.01), x, y);
				else exports.dui_wheel(-e.deltaX * scale, -e.deltaY * scale, x, y);
				schedule();
			},
			{ passive: false },
		);
		let gestureScale = 1;
		canvas.addEventListener("gesturestart", (e) => {
			e.preventDefault();
			gestureScale = 1;
		});
		canvas.addEventListener("gesturechange", (e) => {
			e.preventDefault();
			if (touchMode || !e.scale) return;
			const [x, y] = pos(e);
			exports.dui_zoom(e.scale / gestureScale, x, y);
			gestureScale = e.scale;
			schedule();
		});
		canvas.addEventListener("gestureend", (e) => e.preventDefault());

		const primary = isMac ? MOD_CMD : MOD_CTRL;

		input.addEventListener("keydown", (e) => {
			if (e.isComposing || e.keyCode === 229) return;
			const key = keyOf(e);
			const mods = modsOf(e);
			if (key === KEY_V && (mods & ~MOD_SHIFT) === primary) return;
			exports.dui_key(key, mods, true, e.repeat);
			const special = e.key === "Dead" || e.key === "Process" || e.key === "Unidentified";
			const printable = [...e.key].length === 1;
			if (!special && (!printable || e.ctrlKey || e.metaKey)) e.preventDefault();
			if (e.ctrlKey || e.metaKey) frame();
			else schedule();
		});
		input.addEventListener("keyup", (e) => {
			exports.dui_key(keyOf(e), modsOf(e), false, false);
			schedule();
		});
		const INPUT_KEYS = {
			deleteContentBackward: KEY_INDEX.get("Backspace"),
			deleteContentForward: KEY_INDEX.get("Delete"),
			insertLineBreak: KEY_INDEX.get("Enter"),
			insertParagraph: KEY_INDEX.get("Enter"),
		};

		input.addEventListener("input", (e) => {
			if (e.isComposing || e.inputType.includes("Composition")) return;
			const key = INPUT_KEYS[e.inputType];
			if (key) {
				exports.dui_key(key, 0, true, false);
				frame();
				exports.dui_key(key, 0, false, false);
			} else if ((e.inputType === "insertText" || e.inputType === "insertReplacementText") && e.data) {
				exports.dui_text(writeInput(e.data));
			}
			resetInput();
			schedule();
		});
		input.addEventListener("compositionstart", () => {
			exports.dui_compose(0, 0);
			schedule();
		});
		input.addEventListener("compositionupdate", (e) => {
			const n = writeInput(e.data || "");
			exports.dui_compose(n, n);
			schedule();
		});
		input.addEventListener("compositionend", (e) => {
			exports.dui_compose(0, 0);
			if (e.data) exports.dui_text(writeInput(e.data));
			resetInput();
			schedule();
		});
		input.addEventListener("paste", (e) => {
			e.preventDefault();
			clipboard = e.clipboardData?.getData("text/plain") || "";
			exports.dui_key(KEY_V, primary, true, false);
			frame();
			exports.dui_key(KEY_V, primary, false, false);
			schedule();
		});
		input.addEventListener("blur", () => {
			if (touchMode) {
				keyboard = false;
				return;
			}
			if (document.hasFocus()) setTimeout(() => input.focus({ preventScroll: true }));
		});

		window.addEventListener("focus", () => {
			exports.dui_window_focus(true);
			if (!touchMode) input.focus({ preventScroll: true });
			schedule();
		});
		window.addEventListener("blur", () => {
			exports.dui_window_focus(false);
			schedule();
		});
		window.addEventListener("resize", resize);
		window.visualViewport?.addEventListener("resize", resize);
		window.visualViewport?.addEventListener("scroll", resize);
		window.addEventListener("scroll", () => window.scrollTo(0, 0));

		touchMode = matchMedia("(pointer: coarse)").matches;
		resetInput();
		if (!touchMode) input.focus({ preventScroll: true });
		resize();
	}

	window.dui = { start };
})();
