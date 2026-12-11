// Top bar controls and the overlays: Pause and the pause overlay, the Docs
// menu, the end dialog, notices and the close warning. Also the popup menu
// helper that the task dropdown uses.

import { post } from "./api.js";
import { endDialogLines, endSummary } from "./logic.js";
import { store } from "./main.js";

const MAX_NOTICES = 3;

function byId(id) {
	return document.getElementById(id);
}

function isActive(state) {
	return state.status === "running" || state.status === "paused";
}

// showNotice shows a message that is not modal. It stays until the
// candidate dismisses it, or for hideAfterMs when that is set. The newest
// notices stay when there are too many.
export function showNotice(text, { hideAfterMs = 0 } = {}) {
	const notices = byId("notices");
	const notice = document.createElement("div");
	notice.className = "notice";
	notice.setAttribute("role", "alert");
	const message = document.createElement("span");
	message.className = "notice-text";
	message.textContent = text;
	const dismiss = document.createElement("button");
	dismiss.type = "button";
	dismiss.className = "notice-dismiss";
	dismiss.textContent = "×";
	dismiss.title = "Dismiss";
	dismiss.setAttribute("aria-label", "Dismiss");
	dismiss.addEventListener("click", () => notice.remove());
	notice.append(message, dismiss);
	notices.append(notice);
	while (notices.children.length > MAX_NOTICES) {
		notices.firstElementChild.remove();
	}
	if (hideAfterMs > 0) {
		setTimeout(() => notice.remove(), hideAfterMs);
	}
}

// bindMenu makes button open and close popup. The popup closes on Escape
// (focus goes back to the button), on a click outside, and when close() is
// called. Arrow keys move between the buttons and links of the popup.
// onOpen runs before the popup shows. Returns { close }.
export function bindMenu(button, popup, onOpen) {
	const container = button.parentElement;

	function items() {
		return [...popup.querySelectorAll("a, button:not(:disabled)")];
	}

	function isOpen() {
		return !popup.hidden;
	}

	function open() {
		onOpen?.();
		popup.hidden = false;
		button.setAttribute("aria-expanded", "true");
		document.addEventListener("pointerdown", onOutside, true);
	}

	function close() {
		if (!isOpen()) {
			return;
		}
		popup.hidden = true;
		button.setAttribute("aria-expanded", "false");
		document.removeEventListener("pointerdown", onOutside, true);
	}

	function onOutside(ev) {
		if (!container.contains(ev.target)) {
			close();
		}
	}

	button.addEventListener("click", () => {
		if (isOpen()) {
			close();
		} else {
			open();
		}
	});
	container.addEventListener("keydown", (ev) => {
		if (!isOpen()) {
			return;
		}
		if (ev.key === "Escape") {
			ev.preventDefault();
			close();
			button.focus();
			return;
		}
		if (ev.key !== "ArrowDown" && ev.key !== "ArrowUp") {
			return;
		}
		const list = items();
		if (list.length === 0) {
			return;
		}
		ev.preventDefault();
		const step = ev.key === "ArrowDown" ? 1 : -1;
		const i = list.indexOf(document.activeElement);
		const next = i < 0 ? (step > 0 ? 0 : list.length - 1) : i + step;
		list[(next + list.length) % list.length].focus();
	});
	// Leaving the menu with Tab closes it.
	container.addEventListener("focusout", (ev) => {
		if (ev.relatedTarget && !container.contains(ev.relatedTarget)) {
			close();
		}
	});
	return { close };
}

// Pause and the pause overlay. The opaque overlay covers both panels; the
// workspace is inert meanwhile, so neither keyboard nor screen reader
// reaches the question or the terminal. The question panel is hidden as
// well, so the question stays out of view even if the overlay is not opaque.

function initPause() {
	const pauseButton = byId("pause-button");
	const overlay = byId("pause-overlay");
	const resumeButton = byId("resume-button");
	const workspace = byId("workspace");
	const questionPanel = byId("question-panel");
	const scroller = questionPanel.parentElement; // the scrolling left panel
	let pausedScrollTop = 0;

	pauseButton.addEventListener("click", async () => {
		pauseButton.disabled = true;
		try {
			await post("/api/pause");
		} catch (err) {
			showNotice(`Could not pause the exam: ${err.message}`);
		} finally {
			pauseButton.disabled = false;
		}
	});
	resumeButton.addEventListener("click", async () => {
		resumeButton.disabled = true;
		try {
			await post("/api/resume");
		} catch (err) {
			showNotice(`Could not resume the exam: ${err.message}`);
		} finally {
			resumeButton.disabled = false;
		}
	});

	store.subscribe((state) => {
		const paused = state.status === "paused";
		pauseButton.hidden = !(
			state.mode === "practice" && state.status === "running"
		);
		if (paused === !overlay.hidden) {
			return;
		}
		const resumeHadFocus = document.activeElement === resumeButton;
		overlay.hidden = !paused;
		workspace.inert = paused;
		if (paused) {
			pausedScrollTop = scroller.scrollTop;
		}
		questionPanel.hidden = paused;
		if (!paused) {
			scroller.scrollTop = pausedScrollTop; // hiding reset it to 0
		}
		if (paused) {
			resumeButton.focus();
		} else if (resumeHadFocus && !pauseButton.hidden) {
			pauseButton.focus();
		}
	});
}

// Docs menu: the sites the real exam allows, each in a new browser tab.

function initDocs(exam) {
	const list = byId("docs-list");
	for (const link of exam.docs ?? []) {
		const item = document.createElement("li");
		const a = document.createElement("a");
		a.className = "menu-item";
		a.href = link.url;
		a.target = "_blank";
		a.rel = "noopener noreferrer";
		a.textContent = link.title;
		item.append(a);
		list.append(item);
	}
	const menu = bindMenu(byId("docs-button"), byId("docs-popup"));
	list.addEventListener("click", (ev) => {
		if (ev.target.closest("a")) {
			menu.close();
		}
	});
}

// End dialog. It asks every time and lists the flagged questions and the
// questions never visited, from a fresh state.

async function freshState() {
	try {
		const res = await fetch("/api/state");
		if (res.ok) {
			store.setState(await res.json());
		}
	} catch (err) {
		console.warn("Could not read the state, using the last one:", err);
	}
	return store.state;
}

function initEndDialog(exam) {
	const endButton = byId("end-button");
	const dialog = byId("end-dialog");
	const body = byId("end-dialog-body");
	const error = byId("end-dialog-error");
	const cancel = byId("end-dialog-cancel");
	const confirm = byId("end-dialog-confirm");
	const numbers = exam.questions.map((q) => q.number);
	let opener = null;

	function setBusy(busy) {
		cancel.disabled = busy;
		confirm.disabled = busy;
	}

	endButton.addEventListener("click", async () => {
		opener = document.activeElement;
		endButton.disabled = true;
		const state = await freshState();
		endButton.disabled = false;
		if (!isActive(state) || dialog.open) {
			return;
		}
		const lines = endDialogLines(
			endSummary(numbers, state.visited, state.flagged),
		);
		body.replaceChildren(
			...lines.map((line) => {
				const p = document.createElement("p");
				p.textContent = line;
				return p;
			}),
		);
		error.hidden = true;
		setBusy(false);
		dialog.showModal();
		cancel.focus();
	});

	cancel.addEventListener("click", () => dialog.close());
	// Escape fires cancel. Block it while the end request runs.
	dialog.addEventListener("cancel", (ev) => {
		if (confirm.disabled) {
			ev.preventDefault();
		}
	});
	dialog.addEventListener("close", () => {
		if (opener?.isConnected && !opener.hidden && !opener.disabled) {
			opener.focus();
		}
		opener = null;
	});
	confirm.addEventListener("click", async () => {
		setBusy(true);
		error.hidden = true;
		try {
			await post("/api/end");
			setBusy(false);
			dialog.close();
		} catch (err) {
			error.textContent = `Could not end the exam: ${err.message}`;
			error.hidden = false;
			setBusy(false);
		}
	});

	store.subscribe((state) => {
		endButton.hidden = !isActive(state);
		// The exam ended elsewhere (timeout, another browser tab).
		if (!isActive(state) && dialog.open && !confirm.disabled) {
			dialog.close();
		}
	});
}

// Close warning while the exam runs. The listener exists only then, as a
// beforeunload listener keeps the browser from caching the page.

function warnBeforeUnload(ev) {
	ev.preventDefault();
	ev.returnValue = ""; // older browsers need it
}

function initCloseWarning() {
	let armed = false;
	store.subscribe((state) => {
		const active = isActive(state);
		if (active && !armed) {
			window.addEventListener("beforeunload", warnBeforeUnload);
		} else if (!active && armed) {
			window.removeEventListener("beforeunload", warnBeforeUnload);
		}
		armed = active;
	});
}

// initDialogs wires the top bar controls and the overlays. Call it after
// store.exam is set.
export function initDialogs() {
	const exam = store.exam;
	initPause();
	initDocs(exam);
	initEndDialog(exam);
	initCloseWarning();
}
