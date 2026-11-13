// The draggable border between the question panel and the terminal panel.
// The position is a percentage of the workspace width, kept in localStorage
// as a convenience only.

const STORAGE_KEY = "cksdojo.split";
const MIN_PERCENT = 20;
const MAX_PERCENT = 80;
const DEFAULT_PERCENT = 45;
const KEY_STEP_PERCENT = 2;

function clamp(percent) {
	return Math.min(MAX_PERCENT, Math.max(MIN_PERCENT, percent));
}

function load() {
	try {
		const percent = Number.parseFloat(localStorage.getItem(STORAGE_KEY));
		return Number.isFinite(percent) ? clamp(percent) : DEFAULT_PERCENT;
	} catch {
		return DEFAULT_PERCENT; // storage blocked
	}
}

function save(percent) {
	try {
		localStorage.setItem(STORAGE_KEY, percent.toFixed(1));
	} catch {
		// Storage blocked or full: the position is only a convenience.
	}
}

// initSplitter makes handle resize the first column of the grid container.
// The terminal panel refits through its own ResizeObserver.
export function initSplitter(container, handle) {
	let percent = load();

	const apply = () => {
		container.style.setProperty("--split", `${percent}%`);
		handle.setAttribute("aria-valuenow", String(Math.round(percent)));
	};
	apply();

	handle.addEventListener("pointerdown", (ev) => {
		if (ev.button !== 0) {
			return;
		}
		ev.preventDefault();
		handle.setPointerCapture(ev.pointerId);
		document.body.classList.add("is-resizing");
	});

	handle.addEventListener("pointermove", (ev) => {
		if (!handle.hasPointerCapture(ev.pointerId)) {
			return;
		}
		const rect = container.getBoundingClientRect();
		percent = clamp(((ev.clientX - rect.left) / rect.width) * 100);
		apply();
	});

	// Fires after pointerup and pointercancel.
	handle.addEventListener("lostpointercapture", () => {
		document.body.classList.remove("is-resizing");
		save(percent);
	});

	handle.addEventListener("keydown", (ev) => {
		const step = { ArrowLeft: -KEY_STEP_PERCENT, ArrowRight: KEY_STEP_PERCENT }[
			ev.key
		];
		if (step === undefined) {
			return;
		}
		ev.preventDefault();
		percent = clamp(percent + step);
		apply();
		save(percent);
	});
}
