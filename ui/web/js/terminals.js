// Browser terminals: one xterm.js instance and one WebSocket per terminal id.
// The tabs follow state.terminals. xterm.js and the fit addon are classic
// scripts loaded before this module (globals Terminal and FitAddon).

import { del, post } from "./api.js";
import { shouldForwardInput } from "./logic.js";
import { store } from "./main.js";

const MAX_TERMINALS = 6; // the server limit
const RETRY_FIRST_MS = 1000;
const RETRY_MAX_MS = 5000;
const SCROLLBACK_LINES = 10000;
const CLOSE_QUESTION = "Close this terminal? Its shell ends.";

const encoder = new TextEncoder();
const views = new Map(); // terminal id -> TerminalView
let activeId = null;
let tabList = null;
let addButton = null;
let area = null;
let unsubscribe = null;
let resizeObserver = null;
let fitScheduled = false;

function cssValue(name) {
	return getComputedStyle(document.documentElement)
		.getPropertyValue(name)
		.trim();
}

function terminalOptions() {
	return {
		cursorBlink: true,
		fontFamily: cssValue("--font-mono"),
		fontSize: 14,
		scrollback: SCROLLBACK_LINES,
		theme: {
			background: cssValue("--color-terminal-bg"),
			foreground: cssValue("--color-terminal-fg"),
			cursor: cssValue("--color-terminal-cursor"),
			selectionBackground: cssValue("--color-terminal-selection"),
		},
	};
}

// binaryBytes converts the string of xterm's onBinary (one char per byte).
function binaryBytes(data) {
	const bytes = new Uint8Array(data.length);
	for (let i = 0; i < data.length; i++) {
		bytes[i] = data.charCodeAt(i) & 0xff;
	}
	return bytes;
}

class TerminalView {
	constructor(id) {
		this.id = id;
		this.socket = null;
		this.awaitingReplay = false;
		this.replaying = false; // xterm.js still parses the last replay
		this.replayCount = 0;
		this.retryTimer = 0;
		this.retryDelay = RETRY_FIRST_MS;
		this.disposed = false;
		this.fitted = false; // no size to send before the first fit
		this.sentSize = "";

		this.element = document.createElement("div");
		this.element.className = "term-view";
		area.append(this.element);

		this.term = new globalThis.Terminal(terminalOptions());
		this.fitAddon = new globalThis.FitAddon.FitAddon();
		this.term.loadAddon(this.fitAddon);
		this.term.attachCustomKeyEventHandler((ev) => this.handleKey(ev));
		this.term.onData((data) => this.sendInput(encoder.encode(data)));
		this.term.onBinary((data) => this.sendInput(binaryBytes(data)));
		this.term.onResize(() => this.sendSize());
		this.term.open(this.element);

		this.buildTab();
		this.setActive(false);
		this.connect();
	}

	buildTab() {
		this.tab = document.createElement("div");
		this.tab.className = "tab";

		this.label = document.createElement("button");
		this.label.type = "button";
		this.label.className = "tab-label";
		this.label.textContent = `Term ${this.id}`;
		this.label.addEventListener("click", () => activate(this.id));

		this.status = document.createElement("span");
		this.status.className = "tab-status";
		this.status.textContent = " (reconnecting)";
		this.status.hidden = true;
		this.label.append(this.status);
		this.tab.append(this.label);

		if (this.id !== 1) {
			this.closeButton = document.createElement("button");
			this.closeButton.type = "button";
			this.closeButton.className = "tab-close";
			this.closeButton.textContent = "×";
			this.closeButton.title = `Close Term ${this.id}`;
			this.closeButton.setAttribute("aria-label", `Close Term ${this.id}`);
			this.closeButton.addEventListener("click", () => closeTerminal(this));
			this.tab.append(this.closeButton);
		}
	}

	// connect opens a new socket. The first message on each socket is the
	// server's replay of the scrollback, so the terminal is reset before it
	// is written. That keeps a reconnect free of duplicate lines.
	connect() {
		this.retryTimer = 0;
		const socket = new WebSocket(`ws://${location.host}/ws/term/${this.id}`);
		socket.binaryType = "arraybuffer";
		this.socket = socket;
		this.awaitingReplay = true;
		this.sentSize = "";

		socket.addEventListener("open", () => {
			if (socket !== this.socket) {
				return;
			}
			this.retryDelay = RETRY_FIRST_MS;
			this.status.hidden = true;
			this.sendSize();
		});
		socket.addEventListener("message", (ev) => {
			if (socket !== this.socket || typeof ev.data === "string") {
				return;
			}
			if (this.awaitingReplay) {
				this.awaitingReplay = false;
				this.term.reset();
				this.writeReplay(new Uint8Array(ev.data));
				return;
			}
			this.term.write(new Uint8Array(ev.data));
		});
		socket.addEventListener("close", () => {
			if (socket !== this.socket || this.disposed) {
				return;
			}
			this.socket = null;
			this.status.hidden = false;
			this.retryTimer = setTimeout(() => this.connect(), this.retryDelay);
			this.retryDelay = Math.min(this.retryDelay * 2, RETRY_MAX_MS);
		});
	}

	// writeReplay writes the scrollback replay. The write is asynchronous:
	// replaying stays true until xterm.js has parsed the replay, so the
	// answers to the terminal queries in it are dropped (see sendInput).
	// Write callbacks run in order; only the callback of the newest replay
	// ends the replaying state.
	writeReplay(bytes) {
		const replay = ++this.replayCount;
		this.replaying = true;
		this.term.write(bytes, () => {
			if (replay === this.replayCount) {
				this.replaying = false;
			}
		});
	}

	isOpen() {
		return this.socket !== null && this.socket.readyState === WebSocket.OPEN;
	}

	// sendInput drops input while the socket is down. The server drops it
	// as well while input is blocked (pause, scoring). It also drops what
	// xterm.js sends while it parses a replay or while the page is hidden:
	// these are answers to terminal queries, not keystrokes, and the shell
	// would get them as input. Limitation: two visible windows on the same
	// terminal both answer live queries, so the shell gets each answer twice.
	sendInput(bytes) {
		const forward = shouldForwardInput({
			replaying: this.replaying,
			hidden: document.hidden,
		});
		if (forward && this.isOpen()) {
			this.socket.send(bytes);
		}
	}

	// sendSize tells the server the terminal size, once per socket and size.
	// A view that was never visible sends nothing, so its default size does
	// not shrink a shell that another browser tab shows.
	sendSize() {
		const size = `${this.term.cols}x${this.term.rows}`;
		if (!this.fitted || !this.isOpen() || size === this.sentSize) {
			return;
		}
		this.socket.send(
			JSON.stringify({
				type: "resize",
				cols: this.term.cols,
				rows: this.term.rows,
			}),
		);
		this.sentSize = size;
	}

	// handleKey gives Ctrl+Shift+C and Ctrl+Shift+V the copy and paste of
	// the real exam. Returning false keeps xterm.js from handling the key.
	handleKey(ev) {
		if (!ev.ctrlKey || !ev.shiftKey || ev.altKey || ev.metaKey) {
			return true;
		}
		const key = ev.key.toLowerCase();
		if (key !== "c" && key !== "v") {
			return true;
		}
		ev.preventDefault();
		if (ev.type === "keydown") {
			if (key === "c") {
				this.copySelection();
			} else {
				this.pasteClipboard();
			}
		}
		return false;
	}

	copySelection() {
		const text = this.term.getSelection();
		if (text === "" || !navigator.clipboard) {
			return;
		}
		navigator.clipboard.writeText(text).catch((err) => {
			console.warn("Copy failed:", err);
		});
	}

	pasteClipboard() {
		if (!navigator.clipboard) {
			return;
		}
		navigator.clipboard
			.readText()
			.then((text) => {
				if (text !== "") {
					this.term.paste(text);
				}
			})
			.catch((err) => {
				console.warn("Paste failed:", err);
			});
	}

	setActive(active) {
		this.element.classList.toggle("is-active", active);
		this.tab.classList.toggle("is-active", active);
		if (active) {
			this.label.setAttribute("aria-current", "true");
		} else {
			this.label.removeAttribute("aria-current");
		}
	}

	fit() {
		this.fitAddon.fit();
		this.fitted = true;
		this.sendSize();
	}

	// dispose closes the socket without a reconnect and removes the view.
	dispose() {
		this.disposed = true;
		clearTimeout(this.retryTimer);
		this.socket?.close(1000);
		this.socket = null;
		this.term.dispose();
		this.element.remove();
		this.tab.remove();
	}
}

function activate(id) {
	activeId = id;
	for (const [viewId, view] of views) {
		view.setActive(viewId === id);
	}
	const view = views.get(id);
	if (view) {
		view.fit();
		view.term.focus();
	}
}

// scheduleFit refits the visible terminal once per frame. Hidden terminals
// are fitted when they become active.
function scheduleFit() {
	if (fitScheduled) {
		return;
	}
	fitScheduled = true;
	requestAnimationFrame(() => {
		fitScheduled = false;
		views.get(activeId)?.fit();
	});
}

// syncTerminals adds a view for each new id and removes the views whose id
// is gone. Tabs stay in id order.
function syncTerminals(state) {
	const ids = Array.isArray(state.terminals) ? state.terminals : [];
	for (const [id, view] of views) {
		if (!ids.includes(id)) {
			view.dispose();
			views.delete(id);
		}
	}
	for (const id of ids) {
		if (!views.has(id)) {
			views.set(id, new TerminalView(id));
		}
	}
	// Reorder only on a change, as moving a node can take its focus away.
	const tabs = [...views.keys()]
		.sort((a, b) => a - b)
		.map((id) => views.get(id).tab);
	if (tabs.some((tab, i) => tabList.children[i] !== tab)) {
		tabList.append(...tabs);
	}
	if (!views.has(activeId) && ids.length > 0) {
		activate(Math.min(...ids));
	}
	addButton.disabled = views.size >= MAX_TERMINALS;
}

async function addTerminal() {
	addButton.disabled = true;
	try {
		const state = await post("/api/terminals");
		if (views.has(state.created)) {
			activate(state.created);
		}
	} catch (err) {
		window.alert(`Could not open a terminal: ${err.message}`);
	} finally {
		addButton.disabled = views.size >= MAX_TERMINALS;
	}
}

async function closeTerminal(view) {
	if (!window.confirm(CLOSE_QUESTION)) {
		return;
	}
	view.closeButton.disabled = true;
	try {
		await del(`/api/terminals/${view.id}`);
	} catch (err) {
		if (views.get(view.id) === view) {
			view.closeButton.disabled = false;
			window.alert(`Could not close the terminal: ${err.message}`);
		}
	}
}

// initTerminals builds the tabs from the store and keeps them in step.
export function initTerminals(tabListElement, addButtonElement, areaElement) {
	tabList = tabListElement;
	addButton = addButtonElement;
	area = areaElement;
	addButton.addEventListener("click", addTerminal);
	// Covers window resizes and splitter drags.
	resizeObserver = new ResizeObserver(scheduleFit);
	resizeObserver.observe(area);
	unsubscribe = store.subscribe(syncTerminals);
}

// stopTerminals closes all sockets for good, for a page without a session.
export function stopTerminals() {
	unsubscribe?.();
	resizeObserver?.disconnect();
	for (const view of views.values()) {
		view.dispose();
	}
	views.clear();
}
