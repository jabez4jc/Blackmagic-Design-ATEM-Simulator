// Draws the simulator's multiviews, program, preview and auxes in a browser, the way the app's MultiviewPainter
// (Sources/AtemSimulator/MultiviewWindow.swift and MultiviewEffects.swift) does: keep the two in step.
// The picture comes from /picture (SwitcherPicture as JSON); stills and clip frames from /still and /clip.
// Rectangles are {x, y, w, h} in CSS pixels. Where SwiftUI clips to a layer (soft patterns, luma mattes, a still's
// alpha), drawing goes through an offscreen layer that a mask is composited into.
"use strict";

const canvas = document.getElementById("screen"), screen = canvas.getContext("2d");
const select = document.getElementById("view"), status = document.getElementById("status");
let picture = null, connected = false;

// MARK: Picture, stills and clip frames

async function poll() {
	try {
		const response = await fetch("picture", { cache: "no-store" });
		picture = await response.json();
		connected = true;
		document.getElementById("controls").hidden = !picture.control;
		updateViews();
		answerRequests();
	} catch {
		connected = false;
	}
	setTimeout(poll, connected ? 40 : 1000);
}

/// Images by URL: { version, image } once loaded. Fetched when the picture's version for them changes.
const images = new Map(), loading = new Set();

function image(url, version) {
	if (version === undefined) { images.delete(url); return null; }
	const cached = images.get(url);
	if ((!cached || cached.version !== version) && !loading.has(url)) {
		loading.add(url);
		fetch(url, { cache: "no-store" }).then(r => r.arrayBuffer()).then(buffer => {
			const view = new DataView(buffer), w = view.getUint32(0), h = view.getUint32(4);
			if (w === 0 || h === 0 || buffer.byteLength < 8 + w * h * 4) return;
			const c = document.createElement("canvas");
			c.width = w; c.height = h;
			c.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(buffer, 8, w * h * 4), w, h), 0, 0);
			images.set(url, { version, image: c });
		}).catch(() => {}).finally(() => loading.delete(url));
	}
	return cached ? cached.image : null;
}

const still = slot => image(`still/${slot}`, picture.stills[slot]);

/// The frame numbers uploaded for `clip`, in order.
const clipFrames = clip => Object.keys(picture.clips[clip] || {}).map(Number).sort((a, b) => a - b);
const clipFrame = (clip, frame) => image(`clip/${clip}/${frame}`, (picture.clips[clip] || {})[frame]);

// MARK: The simulator's requests

/// Still captures and chroma samples the simulator asked for, answered once each (other open pages may answer first).
const answered = new Set();
function answerRequests() {
	const requests = picture.requests || { captures: [], samples: [] };
	for (const id of requests.captures) {
		if (answered.has(`c${id}`)) continue;
		answered.add(`c${id}`);
		// Program at the model's frame size, as the app's still capture renders it.
		const [w, h] = picture.frameSize, c = document.createElement("canvas");
		c.width = w; c.height = h;
		const ctx = c.getContext("2d");
		rendering(w, h, () => paintProgram(ctx, w, h, 10010));
		const rgba = ctx.getImageData(0, 0, w, h).data;
		fetch(`capture/${id}`, { method: "POST", body: rgba }).catch(() => {});
	}
	for (const { id, fill, box } of requests.samples) {
		if (answered.has(`s${id}`)) continue;
		answered.add(`s${id}`);
		fetch(`sample/${id}`, { method: "POST", body: JSON.stringify(averageColour(fill, box)) }).catch(() => {});
	}
}

/// The average colour (RGB, 0 … 1) of `source` under a chroma key's sample box.
function averageColour(source, box) {
	const data = rendering(640, 360, () => raster(source, 0)), area = placeSample(box, { x: 0, y: 0, w: 640, h: 360 });
	const x0 = Math.max(0, Math.floor(area.x)), y0 = Math.max(0, Math.floor(area.y));
	const x1 = Math.min(640, Math.ceil(area.x + area.w)), y1 = Math.min(360, Math.ceil(area.y + area.h));
	const sum = [0, 0, 0];
	let count = 0;
	for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) {
		const at = (y * 640 + x) * 4;
		sum[0] += data.data[at]; sum[1] += data.data[at + 1]; sum[2] += data.data[at + 2];
		count++;
	}
	return sum.map(value => count ? value / count / 255 : 0);
}

// MARK: Views

/// The outputs to pick from: each multiview, program, preview and each aux, as [value, label].
function views() {
	const list = (picture.multiviews || []).map(mv => [`multiview${mv.id + 1}`, `Multiview ${mv.id + 1}`]);
	list.push(["program", "Program"], ["preview", "Preview"]);
	auxOutputs().forEach((output, i) => {
		const names = picture.names[output];
		list.push([`aux${i + 1}`, names && (names[0] || names[1]) || `Aux ${i + 1}`]);
	});
	return list;
}

/// The auxes' output sources in order: 8001 …, then a webcam (8200) or Thunderbolt (8300) output.
const auxOutputs = () => Object.keys(picture.aux).map(Number).sort((a, b) => a - b);

let shownViews = "";
function updateViews() {
	const list = views(), key = JSON.stringify(list);
	document.getElementById("model").textContent = `${picture.model} Simulator`;
	document.title = `${select.selectedOptions[0]?.textContent || "ATEM"} · ${picture.model}`;
	if (key === shownViews) return;
	shownViews = key;
	const wanted = location.hash.slice(1) || list[0][0];
	select.replaceChildren(...list.map(([value, label]) => new Option(label, value, false, value === wanted)));
}
select.addEventListener("change", () => { location.hash = select.value; });
window.addEventListener("hashchange", () => { select.value = location.hash.slice(1); });

document.getElementById("fullscreen").addEventListener("click", () => {
	document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen();
});
canvas.addEventListener("dblclick", () => document.getElementById("fullscreen").click());

// The bar hides when the mouse rests, so the picture is clean on a monitor.
const bar = document.getElementById("bar");
let idle;
function wake() {
	bar.classList.remove("idle");
	clearTimeout(idle);
	idle = setTimeout(() => { if (!bar.matches(":hover") && document.activeElement !== select) bar.classList.add("idle"); }, 3000);
}
window.addEventListener("mousemove", wake);
window.addEventListener("keydown", wake);
wake();

// MARK: Frame loop

let time = 0;
function frame() {
	requestAnimationFrame(frame);
	status.style.display = connected && picture ? "none" : "flex";
	if (!picture) return;
	status.textContent = "The simulator isn't reachable. Retrying…";
	time = performance.now() / 1000;
	const view = select.value || "multiview1";
	const [fw, fh] = picture.frameSize || [1920, 1080];
	const multiview = view.startsWith("multiview") ? picture.multiviews.find(mv => mv.id === Number(view.slice(9)) - 1) : null;
	const aspect = multiview || view.startsWith("aux") ? 16 / 9 : fw / fh;
	// Fit the window, centred.
	const ww = window.innerWidth, wh = window.innerHeight;
	const w = Math.min(ww, wh * aspect), h = w / aspect, dpr = window.devicePixelRatio || 1;
	canvas.style.left = `${(ww - w) / 2}px`; canvas.style.top = `${(wh - h) / 2}px`;
	canvas.style.width = `${w}px`; canvas.style.height = `${h}px`;
	if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
		canvas.width = Math.round(w * dpr); canvas.height = Math.round(h * dpr);
	}
	screen.setTransform(dpr, 0, 0, dpr, 0, 0);
	screen.globalAlpha = 1;
	if (multiview) {
		paint(multiview, screen, w, h);
	} else {
		const source = view === "program" ? 10010 : view === "preview" ? 10011 : auxOutputs()[Number(view.slice(3)) - 1];
		paintProgram(screen, w, h, source);
	}
}

// MARK: Layers

/// Offscreen canvases the size of what's being drawn (at least 640 × 360, for rasters), reused across frames.
const pool = [];
let drawing = null;
/// Runs `paint` with layers sized for a `w` × `h` picture instead of the screen.
function rendering(w, h, paint) {
	const before = drawing;
	drawing = { w, h };
	try { return paint(); } finally { drawing = before; }
}
function borrow() {
	const w = Math.max(drawing ? drawing.w : canvas.width, 640), h = Math.max(drawing ? drawing.h : canvas.height, 360);
	const c = pool.pop() || document.createElement("canvas");
	if (c.width !== w || c.height !== h) { c.width = w; c.height = h; }
	const l = c.getContext("2d");
	l.setTransform(1, 0, 0, 1, 0, 0);
	l.globalAlpha = 1; l.globalCompositeOperation = "source-over"; l.filter = "none";
	l.clearRect(0, 0, w, h);
	return c;
}

/// Draws `content` as one picture, cut by `mask` if any (what `mask` draws opaquely shows), onto `ctx`, keeping its
/// transform, clip and opacity.
function layer(ctx, content, mask) {
	const c = borrow(), l = c.getContext("2d");
	l.setTransform(ctx.getTransform());
	content(l);
	if (mask) {
		l.save();
		l.globalCompositeOperation = "destination-in";
		mask(l);
		l.restore();
	}
	ctx.save();
	ctx.setTransform(1, 0, 0, 1, 0, 0);
	ctx.drawImage(c, 0, 0);
	ctx.restore();
	pool.push(c);
}

/// What `source` carries, drawn at 640 × 360, as image data (for keys and sampling).
function raster(source, depth) {
	const c = borrow(), l = c.getContext("2d");
	draw(source, { x: 0, y: 0, w: 640, h: 360 }, l, depth);
	const data = l.getImageData(0, 0, 640, 360);
	pool.push(c);
	return data;
}

/// Image data as a canvas to draw from.
function asImage(data) {
	const c = document.createElement("canvas");
	c.width = data.width; c.height = data.height;
	c.getContext("2d").putImageData(data, 0, 0);
	return c;
}

function withClip(ctx, path, fillRule, content) {
	ctx.save();
	ctx.clip(path, fillRule);
	content(ctx);
	ctx.restore();
}

function withAlpha(ctx, alpha, content) {
	ctx.save();
	ctx.globalAlpha *= alpha;
	content(ctx);
	ctx.restore();
}

// MARK: Shapes and colours

const rectPath = r => { const p = new Path2D(); p.rect(r.x, r.y, r.w, r.h); return p; };
const inset = (r, d) => ({ x: r.x + d, y: r.y + d, w: r.w - 2 * d, h: r.h - 2 * d });
const mid = r => [r.x + r.w / 2, r.y + r.h / 2];

/// A colour from hue (0 … 1), saturation and brightness, as SwiftUI's Color(hue:saturation:brightness:).
function hsb(h, s, v, a = 1) {
	const f = n => { const k = (n + h * 6) % 6; return v - v * s * Math.max(0, Math.min(k, 4 - k, 1)); };
	return `rgba(${Math.round(f(5) * 255)}, ${Math.round(f(3) * 255)}, ${Math.round(f(1) * 255)}, ${a})`;
}

const RED = "#ff3b30", GREEN = "#34c759";

// MARK: Painting

function paint(multiview, ctx, w, h, left = 0, top = 0, depth = 0) {
	ctx.fillStyle = "#000";
	ctx.fillRect(left, top, w, h);
	const overlays = picture.overlays[multiview.id] || {};
	for (const { window, source, rect: [x, y, rw, rh] } of multiview.windows) {
		const rect = { x: left + x * w, y: top + y * h, w: rw * w, h: rh * h };
		withClip(ctx, rectPath(rect), "nonzero", c => draw(source, rect, c, depth));
		const overlay = overlays[window] || { label: true, border: true };
		ctx.strokeStyle = "rgba(255, 255, 255, 0.6)"; ctx.lineWidth = 1;
		ctx.stroke(rectPath(inset(rect, 0.5)));
		const colour = overlay.border && tally(source);
		if (colour) { ctx.strokeStyle = colour; ctx.lineWidth = 4; ctx.stroke(rectPath(inset(rect, 2))); }
		if (overlay.label) label(sourceName(source), rect, ctx);
	}
}

/// Program (or another source) filling the picture.
function paintProgram(ctx, w, h, source) {
	ctx.fillStyle = "#000";
	ctx.fillRect(0, 0, w, h);
	draw(source, { x: 0, y: 0, w, h }, ctx);
}

function tally(source) {
	if (source === 10010 || picture.onProgram.includes(source)) return RED;
	return source === 10011 || picture.onPreview.includes(source) ? GREEN : null;
}

function sourceName(source) {
	const names = picture.names[source];
	if (!names) return `Source ${source}`;
	return names[0] || names[1];
}

function label(text, rect, ctx) {
	const size = Math.max(9, Math.min(18, rect.h * 0.07));
	ctx.font = `600 ${size}px -apple-system, system-ui, "Segoe UI", sans-serif`;
	const tw = ctx.measureText(text).width, th = size * 1.2;
	const box = { x: rect.x + rect.w / 2 - tw / 2 - 6, y: rect.y + rect.h - th - size * 0.8, w: tw + 12, h: th + 4 };
	ctx.fillStyle = "rgba(0, 0, 0, 0.7)";
	ctx.beginPath(); ctx.roundRect(box.x, box.y, box.w, box.h, 2); ctx.fill();
	ctx.fillStyle = "#fff"; ctx.textAlign = "center"; ctx.textBaseline = "middle";
	ctx.fillText(text, box.x + box.w / 2, box.y + box.h / 2);
}

// MARK: Feeds

/// Draws what `source` carries. `depth` stops routing loops (an aux showing itself …), past an aux showing M/E 1 showing
/// 2 showing 3 showing 4 showing an input. Partly transparent, a source is one picture: not each thing it's made of is.
function draw(source, rect, ctx, depth = 0) {
	if (depth >= 6) return;
	if (ctx.globalAlpha < 1) return layer(ctx, l => draw(source, rect, l, depth));
	if (source >= 10010 && source <= 10049 && source % 10 <= 1) {
		const me = Math.floor((source - 10010) / 10);
		return source % 10 === 0 ? drawProgram(me, rect, ctx, depth) : drawPreview(me, rect, ctx, depth);
	}
	if (source >= 7001 && source <= 7004) return drawProgram(0, rect, ctx, depth, source - 7000);
	if (source === 6000 || source === 6001) return drawSuperSource(source - 6000, rect, ctx, depth);
	if (source >= 8001 && source < 9000) {
		const routed = picture.aux[source];
		if (routed !== undefined) draw(routed, rect, ctx, depth + 1);
		return;
	}
	if (source >= 9001 && source <= 9004 && depth < 2) {
		const multiview = picture.multiviews.find(mv => mv.id === source - 9001);
		if (multiview) paint(multiview, ctx, rect.w, rect.h, rect.x, rect.y, depth + 1);
		return;
	}
	if (((source >= 4010 && source <= 4160) || (source >= 5010 && source <= 5040)) && source % 10 === 0) return drawKeyMask(source, rect, ctx, depth);
	if (source > 11000 && source < 11100) return draw(source - 11000, rect, ctx, depth + 1);
	if (source === 0) { ctx.fillStyle = "#000"; return ctx.fillRect(rect.x, rect.y, rect.w, rect.h); }
	if (source === 1000) return colourBars(rect, ctx);
	if (source === 2001 || source === 2002) {
		const [hue, saturation, luma] = picture.colours[source - 2001] || [0, 0, 0.5];
		ctx.fillStyle = hsb(hue / 360, saturation, luma);
		return ctx.fillRect(rect.x, rect.y, rect.w, rect.h);
	}
	if (source >= 3010 && source <= 3049 && source % 10 <= 1) return mediaPlayer(Math.floor((source - 3010) / 10), source % 10 === 1, rect, ctx);
	if (source >= 1 && source <= 999) {
		const feed = inputFeed(source);
		if (feed) return cover(feed, rect, ctx);
	}
	if ((source >= 1 && source <= 999) || (source >= 1301 && source <= 1399) || source === 3210) return testPicture(source, rect, ctx);
	if (source === 3211) { ctx.fillStyle = "#fff"; return ctx.fillRect(rect.x, rect.y, rect.w, rect.h); } // the key of a computer's Thunderbolt picture, which has no transparency here
	panel(sourceName(source), rect, ctx);
}

/// Program: the background, the upstream keys on air, what the transition puts over them, the downstream keys (first
/// mix effect; a clean feed has only some), then fade to black. A preview transition runs on preview instead.
function drawProgram(me, rect, ctx, depth, cleanFeed = 0) {
	const program = picture.program[me];
	if (program === undefined) return;
	const t = picture.transitions[me];
	const transition = t && !t.previewOnly ? t : null;
	drawBackground(program, transition, me, rect, ctx, depth);
	drawKeys(me, transition, rect, ctx, depth);
	if (me === 0) {
		for (const key of cleanFeed ? picture.downstreamKeys.slice(0, picture.cleanFeedKeys[cleanFeed - 1]) : picture.downstreamKeys) {
			if (key.amount > 0) drawDownstreamKey(key, key.amount, rect, ctx, depth);
		}
	}
	const black = picture.fadeToBlack[me];
	if (black > 0) { ctx.fillStyle = `rgba(0, 0, 0, ${black})`; ctx.fillRect(rect.x, rect.y, rect.w, rect.h); }
}

function drawDownstreamKey(key, amount, rect, ctx, depth) {
	withAlpha(ctx, amount, c => {
		if (key.mask) c.clip(rectPath(area(key.mask, rect)));
		drawKeyed(key.fill, key.cut, key.luma, rect, c, depth);
	});
}

/// A key's mask as a source: white where the key shows, on black. 4010, 4020 … by keyer through all the mix effects,
/// 5010 … for downstream keys.
function drawKeyMask(source, rect, ctx, depth) {
	ctx.fillStyle = "#000";
	ctx.fillRect(rect.x, rect.y, rect.w, rect.h);
	const n = source % 1000 / 10 - 1;
	const downstream = source >= 5000 && picture.downstreamKeys[n];
	const upstream = source < 5000 && Object.keys(picture.keys).map(Number).sort((a, b) => a - b).flatMap(me => picture.keys[me])[n];
	if (!downstream && !upstream) return;
	const white = l => { l.fillStyle = "#fff"; l.fillRect(rect.x, rect.y, rect.w, rect.h); };
	// The key on a layer of its own first: a mask must be drawn in one go.
	layer(ctx, white, mask => layer(mask, l => downstream ? drawDownstreamKey(downstream, 1, rect, l, depth) : drawKey(upstream, rect, l, depth), white));
}

function drawBackground(program, transition, me, rect, ctx, depth) {
	const preview = picture.preview[me];
	if (transition && transition.selection & 1 && preview !== undefined) drawTransition(transition, program, preview, rect, ctx, depth + 1);
	else draw(program, rect, ctx, depth + 1);
}

function drawKeys(me, transition, rect, ctx, depth) {
	(picture.keys[me] || []).forEach((key, keyer) => {
		const moving = transition ? (transition.selection & (2 << keyer)) !== 0 : false;
		if (!key.onAir && !moving) return;
		ctx.save();
		if (moving) withTransitionKey(ctx, transition, !key.onAir, rect, c => drawKey(key, rect, c, depth));
		else drawKey(key, rect, ctx, depth);
		ctx.restore();
	});
	if (transition) drawTransitionOverlay(transition, rect, ctx, depth + 1);
}

/// Preview: its background with the keys on air after the next transition. In preview transition mode, what's on program
/// and the transition running on it.
function drawPreview(me, rect, ctx, depth) {
	const preview = picture.preview[me];
	if (preview === undefined) return;
	const transition = picture.transitions[me], program = picture.program[me];
	if (picture.previewTransition.includes(me) && program !== undefined) {
		drawBackground(program, transition, me, rect, ctx, depth);
		return drawKeys(me, transition, rect, ctx, depth);
	}
	draw(preview, rect, ctx, depth + 1);
	const next = picture.nextKeys[me] || 0;
	(picture.keys[me] || []).forEach((key, keyer) => {
		if (key.previewed || key.onAir !== ((next & (1 << keyer)) !== 0)) drawKey(key, rect, ctx, depth);
	});
	if (me === 0) for (const key of picture.downstreamKeys) if (key.onPreview) drawDownstreamKey(key, 1, rect, ctx, depth);
	// While a chroma key samples its colour, preview shows its fill with the sample box on it.
	for (const key of picture.keys[me] || []) {
		if (!key.sample) continue;
		draw(key.fill, rect, ctx, depth + 1);
		ctx.strokeStyle = "#fff"; ctx.lineWidth = Math.max(1, rect.w / 300);
		ctx.stroke(rectPath(placeSample(key.sample, rect)));
	}
}

/// A DVE key in its box with its border; a pattern key's fill through its pattern; luma and chroma keys keyed. Luma,
/// chroma and pattern keys show only inside their mask when it's on.
function drawKey(key, rect, ctx, depth) {
	if (key.type === 3) {
		const box = place(key.x, key.y, key.width, key.height, rect), visible = cropped(box, key.crop);
		withClip(ctx, rectPath(visible), "nonzero", c => draw(key.fill, box, c, depth + 1));
		if (key.border) drawBorder(key.border, visible, rect.h, ctx);
		else { ctx.strokeStyle = "rgba(255, 255, 255, 0.8)"; ctx.lineWidth = Math.max(1, rect.w / 400); ctx.stroke(rectPath(visible)); }
		return;
	}
	ctx.save();
	if (key.mask) ctx.clip(rectPath(area(key.mask, rect)));
	if (key.type === 2) {
		if (key.pattern) withPattern(ctx, key.pattern, rect, c => draw(key.fill, rect, c, depth + 1));
		else draw(key.fill, rect, ctx, depth + 1);
	} else if (key.type === 1 && key.chroma) {
		ctx.drawImage(asImage(chromaKeyed(raster(key.fill, depth + 1), key.chroma)), rect.x, rect.y, rect.w, rect.h);
	} else {
		drawKeyed(key.fill, key.cut, key.luma, rect, ctx, depth);
	}
	ctx.restore();
}

const placeSample = (box, rect) => place(box.x, box.y, box.size * rect.h / rect.w, box.size, rect);

/// The area a mask lets through: its edges are in screen units (x ±16, y ±9, up positive).
function area(mask, rect) {
	const [mx, my] = mid(rect);
	const x = e => mx + e / 16 * rect.w / 2, y = e => my - e / 9 * rect.h / 2;
	return { x: x(Math.min(mask.left, mask.right)), y: y(Math.max(mask.top, mask.bottom)),
	         w: Math.abs(x(mask.right) - x(mask.left)), h: Math.abs(y(mask.bottom) - y(mask.top)) };
}

/// `frame` with a crop's share of it cut off each edge.
function cropped(frame, crop) {
	if (!crop) return frame;
	const left = frame.w * crop.left, top = frame.h * crop.top;
	return { x: frame.x + left, y: frame.y + top, w: Math.max(0, frame.w - left - frame.w * crop.right), h: Math.max(0, frame.h - top - frame.h * crop.bottom) };
}

/// A border's outer part outside `visible` and inner part inside it. Widths are fractions of `height`.
function drawBorder(border, visible, height, ctx) {
	const [sides, ends] = border.outer.map(width => width * height), inner = border.inner;
	const ring = rectPath({ x: visible.x - sides, y: visible.y - ends, w: visible.w + 2 * sides, h: visible.h + 2 * ends });
	const left = Math.min(inner.left * height, visible.w / 2), top = Math.min(inner.top * height, visible.h / 2);
	ring.addPath(rectPath({ x: visible.x + left, y: visible.y + top, w: Math.max(0, visible.w - left - inner.right * height), h: Math.max(0, visible.h - top - inner.bottom * height) }));
	ctx.fillStyle = hsb(border.hue, border.saturation, border.luma, border.opacity);
	ctx.fill(ring, "evenodd");
}

/// A rectangle from a centre in screen units (x ±16, y ±9, up positive) and a size where 1 is the whole picture.
function place(x, y, width, height, rect) {
	const w = rect.w * width, h = rect.h * height, [mx, my] = mid(rect);
	return { x: mx + x / 16 * rect.w / 2 - w / 2, y: my - y / 9 * rect.h / 2 - h / 2, w, h };
}

function drawSuperSource(id, rect, ctx, depth) {
	const superSource = picture.superSources[id];
	if (!superSource) return panel(`SuperSource ${id + 1}`, rect, ctx);
	if (!superSource.artInFront) draw(superSource.art, rect, ctx, depth + 1);
	else { ctx.fillStyle = "#000"; ctx.fillRect(rect.x, rect.y, rect.w, rect.h); }
	for (const box of superSource.boxes) {
		const frame = place(box.x, box.y, box.size, box.size, rect), visible = cropped(frame, box.crop);
		withClip(ctx, rectPath(visible), "nonzero", c => draw(box.source, frame, c, depth + 1));
		if (box.border) drawBorder(box.border, visible, rect.h, ctx);
	}
	if (superSource.artInFront) drawKeyed(superSource.art, superSource.artCut, superSource.artKey, rect, ctx, depth);
}

/// A moving test picture in a colour of its own, with the source's short name.
function testPicture(source, rect, ctx) {
	const hue = (source * 47 % 360) / 360;
	const gradient = ctx.createLinearGradient(rect.x, rect.y, rect.x + rect.w, rect.y + rect.h);
	gradient.addColorStop(0, hsb(hue, 0.55, 0.6));
	gradient.addColorStop(1, hsb((hue + 0.08) % 1, 0.75, 0.22));
	ctx.fillStyle = gradient;
	ctx.fillRect(rect.x, rect.y, rect.w, rect.h);
	const sweep = (time * 0.2 + source * 0.37) % 1;
	ctx.fillStyle = "rgba(255, 255, 255, 0.3)";
	ctx.fillRect(rect.x + rect.w * sweep, rect.y, rect.w * 0.02, rect.h);
	const bob = Math.sin(time * 1.3 + source) * rect.h * 0.06;
	const short = picture.names[source] ? picture.names[source][1] : `${source}`;
	ctx.font = `900 ${rect.h * 0.22}px -apple-system, system-ui, "Segoe UI", sans-serif`;
	ctx.fillStyle = "rgba(255, 255, 255, 0.85)"; ctx.textAlign = "center"; ctx.textBaseline = "middle";
	ctx.fillText(short, rect.x + rect.w / 2, rect.y + rect.h / 2 - rect.h * 0.08 + bob);
}

function colourBars(rect, ctx) {
	const bars = ["#fff", "#ff0", "#0ff", "#0f0", "#f0f", "#f00", "#00f"];
	const width = rect.w / bars.length;
	ctx.fillStyle = "#000";
	ctx.fillRect(rect.x, rect.y, rect.w, rect.h);  // 75% bars, which nothing behind shows through
	withAlpha(ctx, 0.75, c => bars.forEach((colour, i) => { c.fillStyle = colour; c.fillRect(rect.x + i * width, rect.y, width + 1, rect.h); }));
}

/// A media player shows the still or clip it's set to when that was uploaded here; otherwise a panel naming it.
function mediaPlayer(player, key, rect, ctx) {
	const shown = media(player);
	if (!shown) {
		const playing = picture.mediaPlayerClips[player], slot = picture.mediaPlayerStills[player];
		const what = playing ? ` · clip ${playing.clip + 1}` : slot !== undefined ? ` · still ${slot + 1}` : "";
		return panel(`MP${player + 1}${key ? " key" : ""}${what}`, rect, ctx);
	}
	ctx.fillStyle = "#000";
	ctx.fillRect(rect.x, rect.y, rect.w, rect.h);
	if (!shown.image) return;
	if (!key) return fit(shown.image, rect, ctx);
	// The key output: the picture's transparency, white where it's opaque.
	layer(ctx, l => { l.fillStyle = "#fff"; l.fillRect(rect.x, rect.y, rect.w, rect.h); }, l => fit(shown.image, rect, l));
}

/// What was uploaded here for a media player to show: its clip's current frame or its still, as { image } (without one
/// until it has loaded).
function media(player) {
	const playing = picture.mediaPlayerClips[player], slot = picture.mediaPlayerStills[player];
	const frames = playing ? clipFrames(playing.clip) : [];
	if (frames.length) return { image: clipFrame(playing.clip, frames[Math.min(playing.frame, frames.length - 1)]) };
	return slot !== undefined && picture.stills[slot] !== undefined ? { image: still(slot) } : null;
}

/// The video or image file given to `input`, playing (muted and looping), once it can be drawn.
const feeds = new Map();
function inputFeed(input) {
	const file = picture.inputs && picture.inputs[input];
	let feed = feeds.get(input);
	if (feed && (!file || feed.version !== file.version)) {
		if (feed.element.pause) { feed.element.pause(); feed.element.removeAttribute("src"); feed.element.load(); }
		feeds.delete(input);
		feed = null;
	}
	if (!file) return null;
	if (!feed) {
		const url = `input/${input}?v=${file.version}`;
		let element;
		if (file.kind === "image") {
			element = new Image();
			element.src = url;
		} else {
			element = document.createElement("video");
			Object.assign(element, { muted: true, loop: true, playsInline: true, autoplay: true, src: url });
			element.play().catch(() => {});
		}
		feed = { version: file.version, element };
		feeds.set(input, feed);
	}
	const e = feed.element;
	const ready = e instanceof HTMLVideoElement ? e.readyState >= 2 && e.videoWidth > 0 : e.complete && e.naturalWidth > 0;
	return ready ? e : null;
}

/// Fills `rect` with an image or video, cropping what doesn't fit, as the app shows an input's camera or file.
function cover(element, rect, ctx) {
	const w = element.videoWidth || element.naturalWidth, h = element.videoHeight || element.naturalHeight;
	const scale = Math.max(rect.w / w, rect.h / h), dw = w * scale, dh = h * scale;
	withClip(ctx, rectPath(rect), "nonzero", c => c.drawImage(element, rect.x + rect.w / 2 - dw / 2, rect.y + rect.h / 2 - dh / 2, dw, dh));
}

function fit(image, rect, ctx) {
	const scale = Math.min(rect.w / image.width, rect.h / image.height), w = image.width * scale, h = image.height * scale;
	ctx.drawImage(image, rect.x + rect.w / 2 - w / 2, rect.y + rect.h / 2 - h / 2, w, h);
}

function panel(text, rect, ctx) {
	ctx.fillStyle = "#242424";
	ctx.fillRect(rect.x, rect.y, rect.w, rect.h);
	ctx.font = `500 ${Math.max(9, rect.h * 0.08)}px -apple-system, system-ui, "Segoe UI", sans-serif`;
	ctx.fillStyle = "rgba(255, 255, 255, 0.5)"; ctx.textAlign = "center"; ctx.textBaseline = "middle";
	ctx.fillText(text, rect.x + rect.w / 2, rect.y + rect.h / 2 - rect.h * 0.08);
}

// MARK: Keys

/// `fill` cut by `cut`: what was uploaded to a media player by its own alpha when the key is pre-multiplied; anything
/// else by its key source's level (pre-multiplied) or by clip and gain.
function drawKeyed(fill, cut, key, rect, ctx, depth) {
	if (fill >= 3010 && fill <= 3049 && fill % 10 === 0 && cut === fill + 1) {
		const own = media((fill - 3010) / 10);
		if (own && key.preMultiplied && !key.invert) return own.image && fit(own.image, rect, ctx);
		// Nothing uploaded: the panel naming the fill cuts itself, or its name and the key's would run into each other.
		if (!own) cut = fill;
	}
	const matte = lumaMatte(raster(cut, depth + 1), key);
	if (key.preMultiplied) {
		// The fill has been multiplied by the key already, so it isn't again; what's brighter than its key stops at it.
		const m = matte.data, f = raster(fill, depth + 1).data;
		for (let i = 0; i < m.length; i += 4) for (let c = 0; c < 3; c++) m[i + c] = m[i + 3] ? f[i + c] * 255 / m[i + 3] : 0;
		return ctx.drawImage(asImage(matte), rect.x, rect.y, rect.w, rect.h);
	}
	const image = asImage(matte);
	layer(ctx, l => draw(fill, rect, l, depth + 1), l => l.drawImage(image, rect.x, rect.y, rect.w, rect.h));
}

/// White, as opaque as the key source keys: its luma through clip and gain, or as it is for a pre-multiplied key.
/// ponytail: a straight ramp from clip over (1 - gain), not Blackmagic's curve; the same as the app.
function lumaMatte(data, key) {
	const slope = key.preMultiplied ? 1 : 1 / Math.max(0.02, 1 - key.gain), clip = key.preMultiplied ? 0 : key.clip;
	const sign = key.invert ? -1 : 1, bias = key.invert ? 1 + clip * slope : -clip * slope;
	const p = data.data;
	for (let i = 0; i < p.length; i += 4) {
		const luma = (0.2126 * p[i] + 0.7152 * p[i + 1] + 0.0722 * p[i + 2]) / 255 * (p[i + 3] / 255);
		p[i] = p[i + 1] = p[i + 2] = 255;
		p[i + 3] = Math.max(0, Math.min(1, luma * slope * sign + bias)) * 255;
	}
	return data;
}

/// A chroma key applied through a 32³ table of the keyer's answers (as the app's colour cube), nearest entry.
const cubes = new Map();
function chromaKeyed(data, chroma) {
	const id = JSON.stringify(chroma), side = 32;
	let cube = cubes.get(id);
	if (!cube) {
		cube = new Uint8ClampedArray(side * side * side * 4);
		for (let b = 0; b < side; b++) for (let g = 0; g < side; g++) for (let r = 0; r < side; r++) {
			const c = applyChroma(chroma, r / (side - 1), g / (side - 1), b / (side - 1)), at = ((b * side + g) * side + r) * 4;
			cube[at] = c[0] * 255; cube[at + 1] = c[1] * 255; cube[at + 2] = c[2] * 255; cube[at + 3] = c[3] * 255;
		}
		if (cubes.size > 8) cubes.clear();
		cubes.set(id, cube);
	}
	const p = data.data, step = (side - 1) / 255;
	for (let i = 0; i < p.length; i += 4) {
		const at = ((Math.round(p[i + 2] * step) * side + Math.round(p[i + 1] * step)) * side + Math.round(p[i] * step)) * 4;
		p[i] = cube[at]; p[i + 1] = cube[at + 1]; p[i + 2] = cube[at + 2]; p[i + 3] = cube[at + 3] * p[i + 3] / 255;
	}
	return data;
}

/// ChromaKey.apply (Sources/Simulation/ChromaKey.swift): the keyed colour and its opacity, from RGB (0 … 1).
function applyChroma(k, r, g, b) {
	let y = 0.2126 * r + 0.7152 * g + 0.0722 * b, u = (b - y) / 1.8556, v = (r - y) / 1.5748, alpha = 1;
	const length = Math.hypot(k.cb, k.cr);
	if (length > 0.02) {
		const du = k.cb / length, dv = k.cr / length;
		const along = u * du + v * dv, across = Math.abs(u * dv - v * du);
		const keyness = Math.max(0, along - 1.5 * across) / length;
		const removed = Math.min(1, Math.max(0.1, 0.5 - 0.35 * k.background - 0.2 * (k.edge - 0.5)));
		const kept = Math.max(0.02, removed - 0.45 * (1 - k.foreground));
		const t = Math.min(1, Math.max(0, (keyness - kept) / (removed - kept)));
		alpha = 1 - t * t * (3 - 2 * t);
		const cast = Math.max(0, along - 0.5 * across) * k.spill + Math.max(0, along) * k.flare * 0.5;
		u -= du * Math.min(cast, Math.max(0, along));
		v -= dv * Math.min(cast, Math.max(0, along));
	}
	y = (y - 0.5) * (1 + k.contrast) + 0.5 + k.brightness / 2;
	u *= k.saturation; v *= k.saturation;
	const clamp = x => Math.min(1, Math.max(0, x));
	return [clamp(y + 1.5748 * v + k.red / 4), clamp(y - 0.1873 * u - 0.4681 * v + k.green / 4), clamp(y + 1.8556 * u + k.blue / 4), alpha];
}

// MARK: Patterns

/// Draws `content` inside a pattern, softened at its edge, or outside it when inverted.
function withPattern(ctx, pattern, rect, content) {
	layer(ctx, content, l => {
		if (pattern.softness > 0) {
			const t = l.getTransform();
			l.filter = `blur(${pattern.softness * rect.h * 0.08 * Math.hypot(t.a, t.b)}px)`;
		}
		l.fillStyle = "#fff";
		const shape = patternPath(pattern, rect);
		if (pattern.invert) {
			const outside = rectPath({ x: rect.x - rect.w, y: rect.y - rect.h, w: rect.w * 3, h: rect.h * 3 });
			outside.addPath(shape);
			l.fill(outside, "evenodd");
		} else {
			l.fill(shape);
		}
	});
}

/// A pattern's shape: at size 1 it covers the whole picture from wherever its centre is.
function patternPath(pattern, rect) {
	const s = Math.min(1, Math.max(0, pattern.size)), w = rect.w, h = rect.h;
	const cx = rect.x + pattern.x * w, cy = rect.y + pattern.y * h;
	const reachX = Math.max(pattern.x, 1 - pattern.x) * w, reachY = Math.max(pattern.y, 1 - pattern.y) * h;
	const wide = 1 + Math.max(0, pattern.symmetry - 0.5) * 2, tall = 1 + Math.max(0, 0.5 - pattern.symmetry) * 2;
	const maxX = rect.x + w, maxY = rect.y + h;
	const box = (x, y, bw, bh) => rectPath({ x, y, w: bw, h: bh });
	const polygon = points => { const p = new Path2D(); points.forEach(([x, y], i) => i ? p.lineTo(x, y) : p.moveTo(x, y)); p.closePath(); return p; };
	switch (pattern.style) {
		case 0: return box(rect.x, rect.y, s * w, h);
		case 1: return box(rect.x, rect.y, w, s * h);
		case 2: return box(cx - s * reachX, rect.y, 2 * s * reachX, h);
		case 3: return box(rect.x, cy - s * reachY, w, 2 * s * reachY);
		case 4: {
			const bw = s * w / 2 * wide, bh = s * h / 2 * tall, corners = new Path2D();
			for (const [x, y] of [[rect.x, rect.y], [maxX - bw, rect.y], [rect.x, maxY - bh], [maxX - bw, maxY - bh]]) corners.rect(x, y, bw, bh);
			return corners;
		}
		case 5: return box(cx - s * reachX * wide, cy - s * reachY * tall, 2 * s * reachX * wide, 2 * s * reachY * tall);
		case 6: {
			const dx = 2 * s * reachX * wide, dy = 2 * s * reachY * tall;
			return polygon([[cx, cy - dy], [cx + dx, cy], [cx, cy + dy], [cx - dx, cy]]);
		}
		case 7: {
			const radius = s * Math.hypot(reachX, reachY), p = new Path2D();
			p.ellipse(cx, cy, radius * wide, radius * tall, 0, 0, 2 * Math.PI);
			return p;
		}
		case 8: case 9: case 10: case 11: {
			const bw = s * w, bh = s * h;
			return box(pattern.style === 9 || pattern.style === 10 ? maxX - bw : rect.x, pattern.style >= 10 ? maxY - bh : rect.y, bw, bh);
		}
		case 12: return box(cx - s * reachX, rect.y, 2 * s * reachX, s * h);
		case 13: return box(maxX - s * w, cy - s * reachY, s * w, 2 * s * reachY);
		case 14: return box(cx - s * reachX, maxY - s * h, 2 * s * reachX, s * h);
		case 15: return box(rect.x, cy - s * reachY, s * w, 2 * s * reachY);
		default: {
			const corner = pattern.style === 17 ? [maxX, rect.y] : [rect.x, rect.y];
			const across = pattern.style === 17 ? -2 * s * w : 2 * s * w;
			return polygon([corner, [corner[0] + across, corner[1]], [corner[0], corner[1] + 2 * s * h]]);
		}
	}
}

// MARK: Transitions

function drawTransition(t, from, to, rect, ctx, depth) {
	const p = t.position;
	if (t.style === 1) {  // dip: to the dip source, then from it
		draw(p < 0.5 ? from : t.dip, rect, ctx, depth);
		withAlpha(ctx, p < 0.5 ? p * 2 : (p - 0.5) * 2, c => draw(p < 0.5 ? t.dip : to, rect, c, depth));
	} else if (t.style === 2) {
		draw(from, rect, ctx, depth);
		withPattern(ctx, wipeShape(t), rect, c => draw(to, rect, c, depth));
	} else if (t.style === 3 && t.effect < 32) {
		drawDVE(t, from, to, rect, ctx, depth);
	} else if (t.style === 3 && t.effect <= 34) {
		draw(from, rect, ctx, depth);
		withClip(ctx, graphicWipe(t, rect), "nonzero", c => draw(to, rect, c, depth));
	} else if (t.style === 4) {
		draw(from, rect, ctx, depth);
		withAlpha(ctx, stingerCut(t), c => draw(to, rect, c, depth));
	} else {  // mix
		draw(from, rect, ctx, depth);
		withAlpha(ctx, p, c => draw(to, rect, c, depth));
	}
}

/// Where the new picture shows during a wipe: the pattern opening, or backwards the old picture's shape closing.
function wipeShape(t) {
	return t.reverse ? { ...t.wipe, size: 1 - t.position, invert: true } : { ...t.wipe, size: t.position };
}

/// How far a stinger has cut to the new picture (0 … 1): at its trigger point, over its mix rate.
function stingerCut(t) {
	const elapsed = t.position * t.stinger.duration;
	return Math.min(1, Math.max(0, (elapsed - t.stinger.trigger) / t.stinger.mixRate));
}

/// Draws `content` (a key the transition takes on, or off) the way it goes with the background.
function withTransitionKey(ctx, t, on, rect, content) {
	const p = t.position;
	ctx.save();
	if (t.style === 1) {
		ctx.globalAlpha *= on ? Math.max(0, p * 2 - 1) : Math.max(0, 1 - p * 2);
	} else if (t.style === 2) {
		const shape = wipeShape(t);
		if (!on) shape.invert = !shape.invert;
		withPattern(ctx, shape, rect, content);
		return ctx.restore();
	} else if (t.style === 4) {
		const cut = stingerCut(t);
		ctx.globalAlpha *= on ? cut : 1 - cut;
	} else if (t.style === 3 && t.effect >= 32 && t.effect <= 34) {
		const sweep = graphicWipe(t, rect);
		if (on) ctx.clip(sweep);
		else { const rest = rectPath(rect); rest.addPath(sweep); ctx.clip(rest, "evenodd"); }
	} else if (t.style === 3 && t.effect < 32) {
		const places = dvePlacements(t, rect);
		const [own, other] = on ? [places.to, places.from] : [places.from, places.to];
		if (on !== places.newOnTop) { const uncovered = rectPath(rect); uncovered.addPath(outline(other)); ctx.clip(uncovered, "evenodd"); }
		placeContext(ctx, own, rect);
	} else {
		ctx.globalAlpha *= on ? p : 1 - p;
	}
	content(ctx);
	ctx.restore();
}

/// Where the new picture shows during a DVE graphic effect: a spin sweeps round from twelve o'clock, a logo wipe
/// sweeps across.
function graphicWipe(t, rect) {
	const p = t.position;
	if (t.effect === 34) {
		const edge = rect.w * (t.reverse ? 1 - p : p);
		return rectPath(t.reverse ? { x: rect.x + edge, y: rect.y, w: rect.w - edge, h: rect.h } : { x: rect.x, y: rect.y, w: edge, h: rect.h });
	}
	const clockwise = (t.effect === 32) !== t.reverse, radius = Math.hypot(rect.w, rect.h), [cx, cy] = mid(rect);
	const start = -Math.PI / 2, path = new Path2D();
	path.moveTo(cx, cy);
	path.arc(cx, cy, radius, start, start + (clockwise ? 2 : -2) * Math.PI * p, !clockwise);
	path.closePath();
	return path;
}

/// A DVE graphic effect's graphic: on the logo wipe's edge, or spinning in the middle, a third of the picture high.
function drawGraphic(t, rect, ctx, depth) {
	const p = t.position, side = rect.h / 3, [cx, cy] = mid(rect);
	ctx.save();
	if (t.effect === 34) {
		ctx.translate(rect.x + rect.w * (t.reverse ? 1 - p : p) - cx, 0);
	} else {
		ctx.translate(cx, cy);
		ctx.rotate(((t.effect === 32) !== t.reverse ? 2 : -2) * Math.PI * p);
		ctx.translate(-cx, -cy);
	}
	const box = { x: cx - side * 8 / 9, y: cy - side / 2, w: side * 16 / 9, h: side };
	ctx.clip(rectPath(box));
	if (t.graphic.keyed) drawKeyed(t.graphic.fill, t.graphic.cut, t.graphicKey, box, ctx, depth);
	else draw(t.graphic.fill, box, ctx, depth);
	ctx.restore();
}

/// What a transition puts over the background and the keys it takes: a wipe's border, a DVE graphic, a stinger's clip.
function drawTransitionOverlay(t, rect, ctx, depth) {
	const p = t.position;
	if (t.style === 2 && t.border > 0 && p > 0 && p < 1) {
		layer(ctx, l => draw(t.borderSource, rect, l, depth), l => {
			l.strokeStyle = "#fff"; l.lineWidth = t.border * rect.h * 2;
			l.stroke(patternPath(wipeShape(t), rect));
		});
	}
	if (t.style === 3 && t.effect >= 32 && t.effect <= 34 && p > 0 && p < 1) drawGraphic(t, rect, ctx, depth);
	if (t.style === 4) {
		const elapsed = p * t.stinger.duration;
		drawStinger(t, t.stinger.preroll + Math.floor(elapsed), elapsed, rect, ctx);
	}
}

/// A placement's area: its frame turned by `turn` degrees about its middle.
function outline(placement) {
	const f = placement.frame, [cx, cy] = mid(f), a = placement.turn * Math.PI / 180, cos = Math.cos(a), sin = Math.sin(a);
	const corners = [[f.x, f.y], [f.x + f.w, f.y], [f.x + f.w, f.y + f.h], [f.x, f.y + f.h]].map(([x, y]) =>
		[cx + (x - cx) * cos - (y - cy) * sin, cy + (x - cx) * sin + (y - cy) * cos]);
	const path = new Path2D();
	corners.forEach(([x, y], i) => i ? path.lineTo(x, y) : path.moveTo(x, y));
	path.closePath();
	return path;
}

/// Where the old and new pictures are part way through a DVE transition, and whether the new one is on top.
/// ponytail: straight-line moves, no motion curves; the same as the app.
function dvePlacements(t, rect) {
	const sides = [[-1, -1], [0, -1], [1, -1], [-1, 0], [1, 0], [-1, 1], [0, 1], [1, 1]];
	const corners = [[-1, -1], [1, -1], [-1, 1], [1, 1]];
	const effect = t.effect, reverse = t.reverse, p = reverse ? 1 - t.position : t.position;
	const [cx, cy] = mid(rect);
	const box = (scale, side, amount) => ({ x: cx - rect.w * scale / 2 + side[0] * amount * rect.w, y: cy - rect.h * scale / 2 + side[1] * amount * rect.h,
	                                        w: rect.w * scale, h: rect.h * scale });
	const whole = { frame: rect, turn: 0 };
	if (effect < 16) {  // swoosh, spin: the moving picture grows in over the other
		const side = effect < 8 ? sides[effect] : corners[(effect - 8) % 4];
		const turn = effect < 8 ? 0 : (1 - p) * (effect < 12 ? -360 : 360);
		const moving = { frame: box(p, side, (1 - p) * 0.75), turn };
		return reverse ? { from: moving, to: whole, newOnTop: false } : { from: whole, to: moving, newOnTop: true };
	}
	if (effect < 24) {  // squeeze: the old picture shrinks into a side, uncovering the other
		const shrinking = { frame: box(1 - p, sides[effect - 16], p / 2), turn: 0 };
		return reverse ? { from: whole, to: shrinking, newOnTop: true } : { from: shrinking, to: whole, newOnTop: false };
	}
	const side = sides[effect - 24];  // push: the new picture pushes the old one out
	const entering = { frame: box(1, side, 1 - p), turn: 0 }, leaving = { frame: box(1, [-side[0], -side[1]], p), turn: 0 };
	return reverse ? { from: entering, to: leaving, newOnTop: true } : { from: leaving, to: entering, newOnTop: true };
}

/// Moves `ctx` so what's drawn in `rect` lands on `placement`, cut to it.
function placeContext(ctx, placement, rect) {
	ctx.clip(outline(placement));
	const f = placement.frame;
	if (f.w <= 0 || f.h <= 0) return ctx.clip(new Path2D());
	const [fx, fy] = mid(f), [rx, ry] = mid(rect);
	ctx.translate(fx, fy);
	ctx.rotate(placement.turn * Math.PI / 180);
	ctx.scale(f.w / rect.w, f.h / rect.h);
	ctx.translate(-rx, -ry);
}

function drawDVE(t, from, to, rect, ctx, depth) {
	const places = dvePlacements(t, rect);
	const layers = places.newOnTop ? [[from, places.from], [to, places.to]] : [[to, places.to], [from, places.from]];
	for (const [source, placement] of layers) {
		ctx.save();
		placeContext(ctx, placement, rect);
		draw(source, rect, ctx, depth);
		ctx.restore();
	}
}

/// A stinger's clip over the picture, by its own transparency; without uploaded frames, the media player's picture
/// covers the cut instead.
function drawStinger(t, frame, elapsed, rect, ctx) {
	const player = t.stinger.player, playing = picture.mediaPlayerClips[player];
	const frames = playing ? clipFrames(playing.clip) : [];
	if (playing && frames.length) {
		// Pre-multiplied, the clip's own transparency cuts it; otherwise its key does, through clip and gain.
		const fill = 3010 + player * 10;
		if (!t.stingerKey.preMultiplied || t.stingerKey.invert) return drawKeyed(fill, fill + 1, t.stingerKey, rect, ctx, 1);
		const at = playing.playing ? playing.frame : frame;
		const image = clipFrame(playing.clip, frames[Math.min(Math.max(0, at), frames.length - 1)]);
		if (image) ctx.drawImage(image, rect.x, rect.y, rect.w, rect.h);
	} else {
		const half = t.stinger.duration / 2;
		withAlpha(ctx, Math.max(0, 1 - Math.abs(elapsed - t.stinger.trigger) / Math.max(1, half)), c => draw(3010 + player * 10, rect, c, 1));
	}
}

poll();
requestAnimationFrame(frame);
