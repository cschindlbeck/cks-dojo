// The timer bar in the top bar and the time alerts. The client counts down
// locally from the last state while the exam runs; the server decides the
// end.

import { showNotice } from "./dialogs.js";
import {
	alertsCrossed,
	alertText,
	remainingNow,
	shouldTick,
	timerFraction,
	timerLevel,
	timerText,
} from "./logic.js";
import { store } from "./main.js";

const TICK_MS = 1000;
// The official ExamUI only says "a visible alert" shows at 30, 15 and 5
// minutes. Errors stay until dismissed; time alerts hide by themselves.
const ALERT_VISIBLE_MS = 8000;

// A cue for each level, so the level does not show by color alone.
const CUES = {
	normal: { symbol: "", title: "" },
	warning: { symbol: "!", title: "30 minutes or less left" },
	critical: { symbol: "!!", title: "5 minutes or less left" },
};

let el = null;
let state = null;
let receivedAt = 0;
let ticker = 0;
let connected = true;
let lastRemaining = null; // last value shown while running, for the alerts
const fired = new Set(); // alert minutes shown since the page loaded

function render() {
	const now = Date.now();
	const remaining = remainingNow(state, receivedAt, now);

	if (state.status === "running") {
		const crossed = alertsCrossed(lastRemaining, remaining, fired);
		lastRemaining = remaining;
		if (crossed.length > 0) {
			for (const m of crossed) {
				fired.add(m);
			}
			// After a jump (sleeping laptop), only the lowest alert matters.
			showNotice(alertText(crossed[crossed.length - 1]), {
				hideAfterMs: ALERT_VISIBLE_MS,
			});
		}
	} else {
		// No alert for a crossing that happened while the clock stood still.
		lastRemaining = null;
	}

	const ended = state.status === "scoring" || state.status === "ended";
	const level = ended ? "ended" : timerLevel(remaining);
	el.timer.dataset.level = level;
	el.fill.style.setProperty(
		"--timer-fraction",
		String(timerFraction(remaining, state.duration_ms)),
	);

	let text = timerText(remaining);
	let cue = CUES[level] ?? CUES.normal;
	if (ended) {
		text = "Exam ended";
	} else if (state.status === "paused") {
		cue = { symbol: "❚❚", title: "Paused" };
	}
	el.text.textContent = text;
	el.cue.textContent = cue.symbol;
	el.cue.title = cue.title;
	el.cue.hidden = cue.symbol === "";
}

// updateTicker starts or stops the local countdown.
function updateTicker() {
	const tick =
		state !== null && shouldTick({ status: state.status, connected });
	if (tick && ticker === 0) {
		ticker = setInterval(render, TICK_MS);
	} else if (!tick && ticker !== 0) {
		clearInterval(ticker);
		ticker = 0;
	}
}

function onState(next) {
	state = next;
	receivedAt = Date.now();
	updateTicker();
	render();
}

// setTimerConnected stops the countdown while the connection to the server
// is lost. The timer text keeps its last value. The next state starts the
// countdown again from the server's value.
export function setTimerConnected(value) {
	connected = value;
	updateTicker();
}

// initTimer shows the timer and keeps it in step with the store.
export function initTimer() {
	el = {
		timer: document.getElementById("timer"),
		fill: document.getElementById("timer-fill"),
		text: document.getElementById("timer-text"),
		cue: document.getElementById("timer-cue"),
	};
	store.subscribe(onState);
}
