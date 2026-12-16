// The result view in the left panel after the end: scoring, the strict
// "Exam submitted" text, the result table, or the scoring failure with a
// retry. All server text goes in with textContent.

import { post } from "./api.js";
import { showNotice } from "./dialogs.js";
import { resultSummary, resultView } from "./logic.js";
import { store } from "./main.js";

const SCORING_TEXT = "Scoring your exam. This takes a few minutes.";
const SUBMITTED_TEXT =
	"Exam submitted. In the real exam the result arrives by email within 24 hours.";

let container = null;
let renderedKey = "";

function element(tag, className, text) {
	const node = document.createElement(tag);
	if (className) {
		node.className = className;
	}
	if (text !== undefined) {
		node.textContent = text;
	}
	return node;
}

// focusTarget is where the focus goes after a re-render that removed the
// focused element, for example the clicked "Show result" button.
function focusTarget(text, className = "result-status") {
	const node = element("p", className, text);
	node.tabIndex = -1;
	node.dataset.focus = "";
	return node;
}

function actionButton(label, path, failText) {
	const button = element("button", "button button-primary", label);
	button.type = "button";
	button.addEventListener("click", async () => {
		button.disabled = true;
		try {
			await post(path);
		} catch (err) {
			showNotice(`${failText}: ${err.message}`);
			button.disabled = false;
		}
	});
	return button;
}

function submittedView(state) {
	const nodes = [focusTarget(SUBMITTED_TEXT)];
	const show = actionButton(
		"Show result",
		"/api/reveal",
		"Could not show the result",
	);
	// The server reveals only after the scoring.
	if (state.status === "scoring") {
		show.disabled = true;
		nodes.push(element("p", "result-note", SCORING_TEXT));
	}
	nodes.push(show);
	return nodes;
}

function failedView(result) {
	const log = element("pre", "result-log", result.log ?? "");
	return [
		focusTarget(
			`Scoring failed: ${result.failure}`,
			"result-status result-failed",
		),
		actionButton(
			"Retry scoring",
			"/api/score/retry",
			"Could not retry the scoring",
		),
		log,
	];
}

function criteriaRow(criteria) {
	const row = element("tr", "criteria-row");
	const cell = element("td");
	cell.colSpan = 4;
	const list = element("ul", "criteria");
	for (const c of criteria ?? []) {
		const item = element(
			"li",
			c.passed ? "criterion is-pass" : "criterion is-fail",
		);
		const mark = element("span", "criterion-mark", c.passed ? "✓" : "✗");
		mark.setAttribute("aria-hidden", "true");
		const label = element("span", "sr-only", c.passed ? "Pass: " : "Fail: ");
		item.append(mark, label, element("span", "", c.text));
		list.append(item);
	}
	cell.append(list);
	row.append(cell);
	return row;
}

function resultTable(result) {
	const table = element("table", "result-table");
	const head = element("thead");
	const headRow = element("tr");
	for (const title of ["Question", "Title", "Score", "Maximum"]) {
		const th = element("th", "", title);
		th.scope = "col";
		headRow.append(th);
	}
	head.append(headRow);
	const body = element("tbody");
	for (const q of result.questions ?? []) {
		const row = element("tr", "question-row");
		const number = element("th", "", String(q.number));
		number.scope = "row";
		row.append(
			number,
			element("td", "", q.title),
			element("td", "num", String(q.score)),
			element("td", "num", String(q.max)),
		);
		body.append(row, criteriaRow(q.criteria));
	}
	table.append(head, body);
	return table;
}

function scoreView(result, exam) {
	const summary = resultSummary(result, exam.passing_percentage);
	const heading = element(
		"h2",
		`result-verdict ${result.passed ? "is-pass" : "is-fail"}`,
		summary.verdict,
	);
	heading.tabIndex = -1;
	heading.dataset.focus = "";
	const warnings = (result.warnings ?? []).map((text) =>
		element("p", "result-warning", text),
	);
	return [
		heading,
		element("p", "result-total", summary.points),
		...warnings,
		resultTable(result),
	];
}

function render(state, exam) {
	const rv = resultView(state);
	const key = JSON.stringify([rv, state.status, state.result]);
	if (key === renderedKey) {
		return;
	}
	renderedKey = key;
	const hadFocus = container.contains(document.activeElement);
	let nodes = [];
	switch (rv) {
		case "scoring":
			nodes = [focusTarget(SCORING_TEXT)];
			break;
		case "submitted":
			nodes = submittedView(state);
			break;
		case "failed":
			nodes = failedView(state.result);
			break;
		case "result":
			nodes = scoreView(state.result, exam);
			break;
	}
	container.replaceChildren(...nodes);
	if (hadFocus) {
		container.querySelector("[data-focus]")?.focus();
	}
}

// initResult keeps the result view in step with the store.
export function initResult() {
	container = document.getElementById("result-view");
	store.subscribe(render);
}
