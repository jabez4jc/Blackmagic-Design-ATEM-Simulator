"use strict";

// MARK: The demo panel, driving switcher.js in the frame

const frame = document.getElementById("demo-frame"), panel = document.getElementById("panel");
const byId = id => document.getElementById(id);

async function startDemo() {
	const switcher = frame.contentWindow.switcher;
	if (!switcher || startDemo.done) return;
	startDemo.done = true;
	const model = byId("model"), tbar = byId("tbar");
	let dragging = false;

	const bus = (element, choose, verb) => {
		element.replaceChildren(...switcher.sources.map(([id, short, long]) => {
			const button = document.createElement("button");
			button.type = "button"; button.className = "key"; button.textContent = short; button.dataset.source = id;
			button.setAttribute("aria-label", `${long} to ${verb}`);
			button.addEventListener("click", () => choose(id));
			return button;
		}));
	};
	const light = (element, on) => element.setAttribute("aria-pressed", String(on));
	function show() {
		for (const b of byId("program-bus").children) light(b, Number(b.dataset.source) === switcher.program || (switcher.inTransition && Number(b.dataset.source) === switcher.preview));
		for (const b of byId("preview-bus").children) light(b, Number(b.dataset.source) === switcher.preview);
		for (const b of panel.querySelectorAll("[data-style]")) light(b, b.dataset.style === switcher.style);
		light(byId("key1"), switcher.keyOn);
		light(byId("ftb"), switcher.black);
		light(byId("auto"), switcher.inTransition);
		if (!dragging) tbar.value = 100 * switcher.lever;
	}
	const load = async name => {
		await switcher.load(name);
		bus(byId("program-bus"), id => switcher.setProgram(id), "program");
		bus(byId("preview-bus"), id => switcher.setPreview(id), "preview");
		show();
	};

	model.replaceChildren(...(await switcher.models).map(name => new Option(name, name)));
	model.addEventListener("change", () => load(model.value));
	for (const b of panel.querySelectorAll("[data-style]")) b.addEventListener("click", () => switcher.setStyle(b.dataset.style));
	byId("cut").addEventListener("click", () => switcher.cut());
	byId("auto").addEventListener("click", () => switcher.auto());
	byId("key1").addEventListener("click", () => switcher.toggleKey());
	byId("ftb").addEventListener("click", () => switcher.fadeToBlack());
	tbar.addEventListener("input", () => { dragging = true; switcher.lever = tbar.value / 100; });
	tbar.addEventListener("change", () => { dragging = false; show(); });
	frame.contentWindow.addEventListener("switcher", show);
	model.value = "ATEM Television Studio HD8";  // large program and preview, and eight cameras
	await load(model.value);
	panel.disabled = false;
}
frame.addEventListener("load", startDemo);
startDemo();

// MARK: ATEM Software Control's pages, one at a time

const tabs = [...document.querySelectorAll("[role=tab]")];
function choose(tab) {
	for (const t of tabs) {
		const on = t === tab;
		t.setAttribute("aria-selected", String(on));
		t.tabIndex = on ? 0 : -1;
		byId(t.getAttribute("aria-controls")).hidden = !on;
	}
}
for (const tab of tabs) {
	tab.addEventListener("click", () => choose(tab));
	tab.addEventListener("keydown", event => {
		const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[event.key];
		if (!step) return;
		event.preventDefault();
		const next = tabs[(tabs.indexOf(tab) + step + tabs.length) % tabs.length];
		choose(next);
		next.focus();
	});
}
if (tabs.length) choose(tabs[0]);

// MARK: Downloads

// The visitor's own system first (the hero's button is chosen in style.css, by the data-os the page's head sets).
const own = document.querySelector(`.get[data-for="${document.documentElement.dataset.os}"]`);
if (own) document.querySelector(".get").before(own);

// The links in the page are to the release it was written for; point them at the latest one when GitHub answers.
fetch("https://api.github.com/repos/jabez4jc/Blackmagic-Design-ATEM-Simulator/releases/latest").then(r => r.ok ? r.json() : Promise.reject()).then(release => {
	const zip = windows => release.assets.find(a => a.name.endsWith(".zip") && a.name.includes("Windows") === windows);
	for (const [platform, asset] of [["mac", zip(false)], ["windows", zip(true)]]) {
		if (!asset) continue;
		for (const link of document.querySelectorAll(`[data-download=${platform}]`)) link.href = asset.browser_download_url;
		for (const size of document.querySelectorAll(`[data-size=${platform}]`)) size.textContent = `${Math.round(asset.size / 1e6)} MB`;
	}
	for (const version of document.querySelectorAll("[data-version]")) version.textContent = release.tag_name.replace(/^v/, "");
}).catch(() => {});
