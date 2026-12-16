// Pure UI logic without DOM access: timer text and bar, time alerts, the
// lists of the end dialog, question navigation, the result view choice, the
// terminal input filter and the text of the copy buttons.
// Tests: ui/web/jstest/logic.test.js (make test-js).

const MINUTE_MS = 60000;
const SECOND_MS = 1000;

// ALERT_MINUTES are the remaining times that raise an alert, largest first.
export const ALERT_MINUTES = [30, 15, 5];
const WARNING_MINUTES = 30;
const CRITICAL_MINUTES = 5;

function plural(n, one, many) {
	return `${n} ${n === 1 ? one : many}`;
}

// timerText shows whole minutes, rounded up, and seconds in the last minute.
export function timerText(remainingMs) {
	const ms = Math.max(0, remainingMs);
	const seconds = Math.ceil(ms / SECOND_MS);
	if (seconds < 60) {
		return `Time remaining: ${plural(seconds, "second", "seconds")}`;
	}
	const minutes = Math.ceil(ms / MINUTE_MS);
	return `Time remaining: ${plural(minutes, "minute", "minutes")}`;
}

// remainingNow counts down locally from the last state, received at
// receivedAt, while the exam runs. The server decides the end, so this only
// stops at zero.
export function remainingNow(state, receivedAt, now) {
	if (state.status !== "running") {
		return state.remaining_ms;
	}
	const elapsed = Math.max(0, now - receivedAt);
	return Math.max(0, state.remaining_ms - elapsed);
}

// shouldTick decides whether the timer counts down locally. It stands still
// when the exam does not run, and while the connection to the server is lost:
// the server owns the clock, so the timer keeps its last value until the next
// state arrives.
export function shouldTick({ status, connected }) {
	return status === "running" && connected;
}

// timerFraction is the width of the timer bar, 0..1.
export function timerFraction(remainingMs, durationMs) {
	if (!(durationMs > 0)) {
		return 0;
	}
	return Math.min(1, Math.max(0, remainingMs / durationMs));
}

// timerLevel is the color step of the timer bar.
export function timerLevel(remainingMs) {
	if (remainingMs <= CRITICAL_MINUTES * MINUTE_MS) {
		return "critical";
	}
	if (remainingMs <= WARNING_MINUTES * MINUTE_MS) {
		return "warning";
	}
	return "normal";
}

// alertsCrossed returns the alert minutes that the remaining time crossed
// downward from prevMs to nextMs and that have not fired yet, largest first.
// prevMs null means no earlier value (page load, after a pause): no alert.
export function alertsCrossed(prevMs, nextMs, fired) {
	if (prevMs === null || prevMs === undefined) {
		return [];
	}
	return ALERT_MINUTES.filter((m) => {
		const at = m * MINUTE_MS;
		return prevMs > at && nextMs <= at && !fired.has(m);
	});
}

export function alertText(minutes) {
	return `${minutes} minutes remaining.`;
}

// endSummary lists the flagged questions (sorted) and the questions that
// were never visited (in exam order). numbers are the exam's question numbers.
export function endSummary(numbers, visited, flagged) {
	const seen = new Set(visited ?? []);
	const marked = new Set(flagged ?? []);
	return {
		flagged: numbers.filter((n) => marked.has(n)).sort((a, b) => a - b),
		notVisited: numbers.filter((n) => !seen.has(n)),
	};
}

// endDialogLines is the body text of the end dialog.
export function endDialogLines(summary) {
	const lines = [];
	if (summary.flagged.length > 0) {
		lines.push(`Flagged: ${summary.flagged.join(", ")}`);
	} else {
		lines.push("No flagged questions.");
	}
	if (summary.notVisited.length > 0) {
		lines.push(`Not visited: ${summary.notVisited.join(", ")}`);
	}
	return lines;
}

// neighbors gives the question numbers before and after current, or null.
export function neighbors(numbers, current) {
	const i = numbers.indexOf(current);
	if (i < 0) {
		return { prev: null, next: null };
	}
	return {
		prev: i > 0 ? numbers[i - 1] : null,
		next: i < numbers.length - 1 ? numbers[i + 1] : null,
	};
}

export function pointsText(points) {
	return plural(points, "point", "points");
}

// questionMeta is the second header line of a question.
export function questionMeta(points, domain) {
	return domain ? `${pointsText(points)} | ${domain}` : pointsText(points);
}

// resultView decides what the result part of the left panel shows:
// "none" (exam runs), "submitted" (strict before reveal), "scoring",
// "result" or "failed".
export function resultView(state) {
	if (state.status !== "scoring" && state.status !== "ended") {
		return "none";
	}
	if (state.mode === "strict" && !state.result_revealed) {
		return "submitted";
	}
	if (state.status === "scoring" || !state.result) {
		return "scoring";
	}
	return state.result.ok ? "result" : "failed";
}

// resultSummary is the verdict line with percentages and the smaller line
// with points. The score percentage rounds down, so a failed exam never shows
// the passing percentage.
export function resultSummary(result, passingPercentage) {
	const percent =
		result.max > 0 ? Math.floor((result.total * 100) / result.max) : 0;
	return {
		verdict: `${result.passed ? "PASS" : "FAIL"} (${percent}% / ${passingPercentage}%)`,
		points: `Total ${result.total}/${result.max} (pass at ${result.threshold})`,
	};
}

// shouldForwardInput decides whether terminal output of xterm.js (onData,
// onBinary) goes to the shell. While xterm.js parses a scrollback replay,
// it answers the terminal queries in it (device attributes, colors) again;
// such answers must not reach the shell. A hidden page cannot get
// keystrokes, so all its output is such an answer.
export function shouldForwardInput({ replaying, hidden }) {
	return !replaying && !hidden;
}

// clipboardText is the text that a copy button puts on the clipboard. A code
// block ends with a newline; without it, a paste into the terminal does not
// run the last line at once.
export function clipboardText(text) {
	return text.replace(/\n+$/, "");
}
