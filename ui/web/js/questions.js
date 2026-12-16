// The left panel: task dropdown, Previous and Next, the question view with
// the flag toggle, and after the end the switch between result and
// questions. result.js fills the result view.

import { post } from "./api.js";
import { addCopyButtons } from "./copy.js";
import { bindMenu, showNotice } from "./dialogs.js";
import { neighbors, pointsText, questionMeta, resultView } from "./logic.js";
import { store } from "./main.js";

// Dropdown markers: a symbol for the eye and a text for screen readers.
const MARKERS = [
	{ key: "current", symbol: "▸", text: "current" },
	{ key: "visited", symbol: "✓", text: "visited" },
	{ key: "flagged", symbol: "⚑", text: "flagged" },
];

let el = null;
let menu = null; // the task dropdown
let exam = null;
let numbers = [];
const items = new Map(); // question number -> { button, marks }
let shownQuestion = null;
let view = "questions"; // or "result", after the end
let lastResultView = null;
let flagBusy = false;

function byId(id) {
	return document.getElementById(id);
}

function question(number) {
	return exam.questions.find((q) => q.number === number);
}

function canNavigate(state) {
	// The server accepts a move while running and after the end.
	return state.status === "running" || state.status === "ended";
}

// buildTaskList builds one entry per question. The DOM order is title,
// then markers, so the accessible name starts with the title. CSS places
// the current and visited markers in front of the title for the eye.
function buildTaskList() {
	for (const q of exam.questions) {
		const button = document.createElement("button");
		button.type = "button";
		button.className = "menu-item task-item";
		button.addEventListener("click", () => {
			menu.close();
			el.taskButton.focus();
			go(q.number);
		});

		const text = document.createElement("span");
		text.className = "task-text";
		text.textContent = `${q.number}. ${q.title} (${pointsText(q.points)})`;
		button.append(text);

		const marks = {};
		for (const m of MARKERS) {
			const mark = document.createElement("span");
			mark.className = `task-mark task-mark-${m.key}`;
			const symbol = document.createElement("span");
			symbol.setAttribute("aria-hidden", "true");
			symbol.title = m.text;
			symbol.textContent = m.symbol;
			const label = document.createElement("span");
			label.className = "sr-only";
			label.textContent = `, ${m.text}`;
			mark.append(symbol, label);
			button.append(mark);
			marks[m.key] = mark;
		}

		const item = document.createElement("li");
		item.append(button);
		el.taskList.append(item);
		items.set(q.number, { button, marks });
	}
}

function updateTaskList(state) {
	const visited = new Set(state.visited ?? []);
	const flagged = new Set(state.flagged ?? []);
	for (const [number, { button, marks }] of items) {
		const current = number === state.current;
		marks.current.hidden = !current;
		marks.visited.hidden = !visited.has(number);
		marks.flagged.hidden = !flagged.has(number);
		if (current) {
			button.setAttribute("aria-current", "true");
		} else {
			button.removeAttribute("aria-current");
		}
	}
}

function showView(next) {
	view = next;
	const showResult = view === "result";
	el.questionView.hidden = showResult;
	el.resultView.hidden = !showResult;
	el.viewResult.setAttribute("aria-pressed", String(showResult));
	el.viewQuestions.setAttribute("aria-pressed", String(!showResult));
}

async function go(number) {
	if (view === "result") {
		showView("questions");
	}
	if (number === null || number === store.state.current) {
		return;
	}
	try {
		await post("/api/current", { number });
	} catch (err) {
		showNotice(`Could not open question ${number}: ${err.message}`);
	}
}

async function toggleFlag() {
	const number = shownQuestion;
	const flagged = el.flag.checked;
	flagBusy = true;
	el.flag.disabled = true;
	try {
		await post("/api/flag", { number, flagged });
	} catch (err) {
		showNotice(`Could not change the flag: ${err.message}`);
	} finally {
		flagBusy = false;
		render(store.state);
	}
}

function renderQuestion(state) {
	const q = question(state.current);
	if (q && q.number !== shownQuestion) {
		shownQuestion = q.number;
		el.title.textContent = `Question ${q.number} | ${q.title}`;
		el.meta.textContent = questionMeta(q.points, q.domain);
		// Server-rendered from the exam's own Markdown, raw HTML disabled.
		el.body.innerHTML = q.html;
		// A link must not replace the exam page.
		for (const a of el.body.querySelectorAll("a[href]")) {
			a.target = "_blank";
			a.rel = "noopener noreferrer";
		}
		addCopyButtons(el.body);
		el.panel.scrollTop = 0;
	}
	el.flag.checked = (state.flagged ?? []).includes(shownQuestion);
	el.flag.disabled = flagBusy || state.status !== "running";
}

function render(state) {
	const navigable = canNavigate(state);
	const { prev, next } = neighbors(numbers, state.current);
	const position = numbers.indexOf(state.current) + 1;
	el.taskLabel.textContent = `Task ${position} of ${numbers.length}`;
	el.taskButton.disabled = !navigable;
	const focused = document.activeElement;
	el.prev.disabled = !navigable || prev === null;
	el.next.disabled = !navigable || next === null;
	// Keep the focus when Next or Previous reaches the end of the list.
	if (focused === el.next && el.next.disabled && !el.prev.disabled) {
		el.prev.focus();
	} else if (focused === el.prev && el.prev.disabled && !el.next.disabled) {
		el.next.focus();
	}
	if (!navigable) {
		menu.close();
	}
	updateTaskList(state);
	renderQuestion(state);

	// After the end: show the result whenever it changes (scoring started,
	// result arrived, result revealed), the questions on request.
	const rv = resultView(state);
	el.viewSwitch.hidden = rv === "none";
	if (rv === "none") {
		showView("questions");
	} else if (rv !== lastResultView) {
		showView("result");
	}
	lastResultView = rv;
}

// initQuestions builds the left panel and keeps it in step with the store.
// Call it after store.exam is set.
export function initQuestions() {
	exam = store.exam;
	numbers = exam.questions.map((q) => q.number);
	el = {
		panel: byId("question-panel").parentElement,
		viewSwitch: byId("view-switch"),
		viewResult: byId("view-result"),
		viewQuestions: byId("view-questions"),
		taskButton: byId("task-button"),
		taskLabel: byId("task-label"),
		taskList: byId("task-list"),
		prev: byId("prev-button"),
		next: byId("next-button"),
		questionView: byId("question-view"),
		resultView: byId("result-view"),
		title: byId("question-title"),
		meta: byId("question-meta"),
		body: byId("question-body"),
		flag: byId("flag-toggle"),
	};
	menu = bindMenu(el.taskButton, byId("task-popup"), () => {
		// Open with the current question in view.
		requestAnimationFrame(() => {
			items
				.get(store.state.current)
				?.button.scrollIntoView({ block: "nearest" });
		});
	});
	buildTaskList();

	el.prev.addEventListener("click", () => {
		go(neighbors(numbers, store.state.current).prev);
	});
	el.next.addEventListener("click", () => {
		go(neighbors(numbers, store.state.current).next);
	});
	el.flag.addEventListener("change", toggleFlag);
	el.viewResult.addEventListener("click", () => showView("result"));
	el.viewQuestions.addEventListener("click", () => showView("questions"));

	store.subscribe(render);
}
