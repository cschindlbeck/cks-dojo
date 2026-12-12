// Entry point of the exam UI: the state store and the boot sequence.
//
// Modules that main.js imports may import store back from here. This import
// cycle is safe as long as they use store only inside functions, never at
// the top level of the module.

import { initDialogs } from "./dialogs.js";
import { initQuestions } from "./questions.js";
import { initResult } from "./result.js";
import { initSplitter } from "./splitter.js";
import { initTerminals, stopTerminals } from "./terminals.js";
import { initTimer, setTimerConnected } from "./timer.js";

const NOT_CONNECTED =
	"This page is not connected to a running exam session. Open the URL that cks-dojo printed in the terminal.";
const STREAM_RETRY_MS = 2000;

const subscribers = new Set();

// store holds the exam (GET /api/exam) and the latest state. A subscriber
// fn(state, exam) runs on every change, and once right away if a state
// exists. subscribe returns the function that removes fn again.
export const store = {
	exam: null,
	state: null,

	subscribe(fn) {
		subscribers.add(fn);
		if (store.state !== null) {
			notify(fn, store.state, store.exam);
		}
		return () => subscribers.delete(fn);
	},

	setState(state) {
		store.state = state;
		for (const fn of [...subscribers]) {
			notify(fn, state, store.exam);
		}
	},
};

// notify keeps one failing subscriber from blocking the others.
function notify(fn, state, exam) {
	try {
		fn(state, exam);
	} catch (err) {
		console.error("State subscriber failed:", err);
	}
}

class NotConnectedError extends Error {}

async function getJSON(path) {
	const res = await fetch(path);
	if (res.status === 403) {
		throw new NotConnectedError(NOT_CONNECTED);
	}
	if (!res.ok) {
		throw new Error(`${path} answered ${res.status}`);
	}
	return res.json();
}

let eventSource = null;
let stopped = false;

// setConnected shows or hides the lost-connection notice in the top bar
// and stops or starts the local countdown.
function setConnected(connected) {
	document.getElementById("connection-notice").hidden = connected;
	setTimerConnected(connected);
}

// openEventStream applies each state event to the store. The browser
// reconnects by itself after a network error. It gives up only after an
// answer that is not an event stream, for example a 403 after the server
// restarted with a new token. Then reopenEventStream decides. From an error
// until the next state event, the page shows that the connection is lost.
function openEventStream() {
	const source = new EventSource("/api/events");
	eventSource = source;
	source.addEventListener("state", (ev) => {
		let state;
		try {
			state = JSON.parse(ev.data);
		} catch (err) {
			console.error("Invalid state event:", err);
			return;
		}
		setConnected(true);
		store.setState(state);
	});
	source.addEventListener("error", () => {
		if (stopped) {
			return;
		}
		setConnected(false);
		if (source.readyState === EventSource.CLOSED) {
			setTimeout(reopenEventStream, STREAM_RETRY_MS);
		}
	});
}

async function reopenEventStream() {
	if (stopped) {
		return;
	}
	let status = 0;
	try {
		status = (await fetch("/api/state")).status;
	} catch {
		// Server not reachable: try again below.
	}
	if (status === 403) {
		showFatal(NOT_CONNECTED);
	} else if (status === 200) {
		openEventStream();
	} else {
		setTimeout(reopenEventStream, STREAM_RETRY_MS);
	}
}

// showFatal replaces the page with a message and stops all connections.
function showFatal(message) {
	stopped = true;
	eventSource?.close();
	stopTerminals();
	document.getElementById("app").hidden = true;
	document.getElementById("overlay-root").hidden = true;
	const fatal = document.getElementById("fatal");
	fatal.textContent = message;
	fatal.hidden = false;
}

// showTitle shows the exam name and the mode. The mode of a session does
// not change.
function showTitle() {
	document.getElementById("exam-name").textContent = store.exam.name;
	document.getElementById("exam-mode").textContent = store.state.mode;
	document.title = `${store.exam.name} | CKS Dojo`;
}

async function boot() {
	initSplitter(
		document.getElementById("workspace"),
		document.getElementById("splitter"),
	);
	store.exam = await getJSON("/api/exam");
	store.setState(await getJSON("/api/state"));
	showTitle();
	initTimer();
	initDialogs();
	initQuestions();
	initResult();
	openEventStream();
	initTerminals(
		document.getElementById("terminal-tabs"),
		document.getElementById("terminal-add"),
		document.getElementById("terminal-area"),
	);
}

boot().catch((err) => {
	if (err instanceof NotConnectedError) {
		showFatal(NOT_CONNECTED);
		return;
	}
	console.error("Boot failed:", err);
	showFatal(
		`Could not load the exam: ${err.message}. Reload the page to try again.`,
	);
});
