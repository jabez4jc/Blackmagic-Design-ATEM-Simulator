// A small stand-in for the simulator, so the app's viewer.js can run on the website: answers its /picture requests from
// snapshots the simulator gave for each model (pictures.json), changed by the panel on the page. One mix effect only.
"use strict";

(() => {
	const RATE = 1000;  // ms for a transition or a fade to black
	const STYLES = { mix: 0, dip: 1, wipe: 2, dve: 3 };
	const calm = matchMedia("(prefers-reduced-motion: reduce)");
	const realFetch = window.fetch.bind(window), realFrame = window.requestAnimationFrame.bind(window);
	const models = realFetch("pictures.json").then(r => r.json());
	let state = null, style = "mix", running = null, fading = null, black = false, visible = true, dirty = true;
	let flipped = false;  // the T-bar rests at whichever end its last transition finished at
	let ready; const loaded = new Promise(resolve => { ready = resolve; });

	/// viewer.js polls "picture"; anything else it asks for (stills, clips) the demo doesn't have.
	window.fetch = async url => {
		if (url !== "picture") throw new Error(`The demo has no ${url}`);
		await loaded;
		return { json: async () => state };
	};

	// Draw only while on screen, and with reduced motion only after a change (the test pictures move otherwise).
	window.requestAnimationFrame = callback => realFrame(now => {
		if (visible && (!calm.matches || dirty)) { dirty = false; callback(now); }
		else setTimeout(() => window.requestAnimationFrame(callback), 100);
	});
	new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; }).observe(document.documentElement);
	window.addEventListener("resize", () => { dirty = true; });

	/// A border around a key or SuperSource box, its width a fraction of the picture's height.
	function border(width) {
		return { outer: [width, width], inner: { top: 0, bottom: 0, left: 0, right: 0 }, hue: 0, saturation: 0, luma: 1, opacity: 1 };
	}

	/// Red and green tally: what's on program (preview too during a transition, and the key) and preview, inside SuperSource too.
	function tally() {
		const inside = source => source === 6000 && state.superSources[0] ? [source, state.superSources[0].art, ...state.superSources[0].boxes.map(box => box.source)] : [source];
		const key = state.keys[0][0], keyed = key.onAir ? [key.fill] : [];
		state.onProgram = [state.program[0], ...(state.transitions[0] ? [state.preview[0]] : []), ...keyed].flatMap(inside);
		state.onPreview = inside(state.preview[0]);
	}

	function changed() {
		tally();
		dirty = true;
		window.dispatchEvent(new Event("switcher"));
	}

	function transition(position) {
		return {
			position, style: STYLES[style], selection: 1, previewOnly: false, reverse: false, dip: 2002,
			wipe: { style: 7, size: position, symmetry: 0.5, softness: 0.1, x: 0.5, y: 0.5, invert: false }, border: 0, borderSource: 2001,
			effect: 27,  // push from the left
			graphic: { fill: 0, cut: 0, keyed: false }, graphicKey: {}, stinger: {},
		};
	}

	/// Calls `step` with 0 … 1 over `RATE`, then `done`. Returns what cancels it.
	function run(step, done) {
		const start = performance.now();
		const timer = setInterval(() => {
			const p = Math.min(1, (performance.now() - start) / RATE);
			step(p);
			if (p === 1) { clearInterval(timer); done(); }
			changed();
		}, 1000 / 60);
		return () => clearInterval(timer);
	}

	/// The transition reached its end: the buses swap, and the T-bar's next move is back the other way.
	function complete() { flipped = !flipped; switcher.cut(); }

	const stop = () => { if (running) running(); running = null; };

	const switcher = {
		models: models.then(all => Object.keys(all)),
		get style() { return style; },
		get program() { return state.program[0]; },
		get preview() { return state.preview[0]; },
		get keyOn() { return state.keys[0][0].onAir; },
		get black() { return black; },
		get position() { return state.transitions[0] ? state.transitions[0].position : 0; },
		get inTransition() { return Boolean(state && state.transitions[0]); },
		/// The sources the panel has buttons for, as [id, short name, long name].
		get sources() {
			return [1, 2, 3, 4, 5, 6, 7, 8, 6000, 1000].filter(id => state.names[id] && (id !== 6000 || state.superSources[0]))
				.map(id => [id, state.names[id][1].trim() || String(id), state.names[id][0].trim() || `Input ${id}`]);
		},

		async load(model) {
			const all = await models;
			stop();
			if (fading) { fading(); fading = null; }
			black = false;
			state = structuredClone(all[model]);
			// Start tidy: camera 1 on air, 2 next, nothing keyed, tally borders on; the rest is as recorded.
			state.program[0] = 1; state.preview[0] = 2;
			state.stills = {}; state.clips = {};
			state.transitions = {}; state.fadeToBlack = { 0: 0 }; state.nextKeys = {};
			for (const keys of Object.values(state.keys)) for (const key of keys) { key.onAir = false; key.previewed = false; }
			for (const key of state.downstreamKeys) key.amount = 0;
			for (const windows of Object.values(state.overlays)) for (const overlay of Object.values(windows)) overlay.border = true;
			state.colours[0] = [212, 0.7, 0.3]; state.colours[1] = [0, 0, 0.92];
			state.keys[0][0] = { type: 3, fill: 4, cut: 0, onAir: false, previewed: false, luma: {}, x: 8.6, y: 4.6, width: 0.36, height: 0.36,
			                     border: border(0.008) };
			if (state.superSources[0]) {
				state.superSources[0] = { art: 2001, artCut: 0, artInFront: false, artKey: {},
				                          boxes: [{ source: 1, x: -7.6, y: 0, size: 0.44, border: border(0.006) }, { source: 3, x: 7.6, y: 0, size: 0.44, border: border(0.006) }] };
			}
			// The ATEM Mini has no multiview: show its program.
			location.replace(state.multiviews.length ? "#multiview1" : "#program");
			ready();
			changed();
		},
		setProgram(source) { state.program[0] = source; changed(); },
		setPreview(source) { state.preview[0] = source; changed(); },
		setStyle(name) { style = name; if (state.transitions[0]) state.transitions[0].style = STYLES[name]; changed(); },
		toggleKey() { const key = state.keys[0][0]; key.onAir = !key.onAir; changed(); },
		cut() {
			stop();
			delete state.transitions[0];
			[state.program[0], state.preview[0]] = [state.preview[0], state.program[0]];
			changed();
		},
		/// Finishes from wherever the T-bar left it.
		auto() {
			if (running) return;
			const from = switcher.position;
			running = run(p => { state.transitions[0] = transition(from + (1 - from) * p); }, complete);
		},
		/// The T-bar, from 0 (bottom) to 1 (top).
		get lever() { return flipped ? 1 - switcher.position : switcher.position; },
		set lever(value) {
			stop();
			const position = flipped ? 1 - value : value;
			if (position >= 1) return complete();
			if (position <= 0) delete state.transitions[0]; else state.transitions[0] = transition(position);
			changed();
		},
		fadeToBlack() {
			if (fading) return;
			black = !black;
			const to = black;
			fading = run(p => { state.fadeToBlack[0] = to ? p : 1 - p; }, () => { fading = null; });
			changed();
		},
	};
	window.switcher = switcher;
})();
