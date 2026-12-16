// Tests of the pure UI logic. Run with: make test-js
// The file lives outside ui/web/js, so the binary does not embed it.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import {
	alertsCrossed,
	alertText,
	clipboardText,
	endDialogLines,
	endSummary,
	neighbors,
	pointsText,
	questionMeta,
	remainingNow,
	resultSummary,
	resultView,
	shouldForwardInput,
	shouldTick,
	timerFraction,
	timerLevel,
	timerText,
} from "../js/logic.js";

const MIN = 60000;

describe("timerText", () => {
	test("whole minutes, rounded up", () => {
		assert.equal(timerText(87 * MIN), "Time remaining: 87 minutes");
		assert.equal(timerText(86 * MIN + 1), "Time remaining: 87 minutes");
		assert.equal(timerText(2 * MIN), "Time remaining: 2 minutes");
		assert.equal(timerText(MIN + 1), "Time remaining: 2 minutes");
	});

	test("singular minute", () => {
		assert.equal(timerText(MIN), "Time remaining: 1 minute");
		assert.equal(timerText(59001), "Time remaining: 1 minute");
	});

	test("seconds below 60 s", () => {
		assert.equal(timerText(59000), "Time remaining: 59 seconds");
		assert.equal(timerText(30500), "Time remaining: 31 seconds");
		assert.equal(timerText(2000), "Time remaining: 2 seconds");
		assert.equal(timerText(1), "Time remaining: 1 second");
		assert.equal(timerText(0), "Time remaining: 0 seconds");
	});

	test("negative counts as zero", () => {
		assert.equal(timerText(-500), "Time remaining: 0 seconds");
	});
});

describe("remainingNow", () => {
	const state = { status: "running", remaining_ms: 10 * MIN };

	test("counts down from the receive time while running", () => {
		assert.equal(remainingNow(state, 1000, 1000), 10 * MIN);
		assert.equal(remainingNow(state, 1000, 4500), 10 * MIN - 3500);
	});

	test("never below zero", () => {
		assert.equal(remainingNow(state, 0, 11 * MIN), 0);
	});

	test("stands still when not running", () => {
		for (const status of ["paused", "scoring", "ended"]) {
			assert.equal(
				remainingNow({ ...state, status }, 0, 5 * MIN),
				10 * MIN,
				status,
			);
		}
	});

	test("a clock that goes back does not add time", () => {
		assert.equal(remainingNow(state, 5000, 1000), 10 * MIN);
	});
});

describe("timerFraction", () => {
	test("remaining over duration", () => {
		assert.equal(timerFraction(30 * MIN, 120 * MIN), 0.25);
		assert.equal(timerFraction(120 * MIN, 120 * MIN), 1);
		assert.equal(timerFraction(0, 120 * MIN), 0);
	});

	test("clamped to 0..1", () => {
		assert.equal(timerFraction(-1, 120 * MIN), 0);
		assert.equal(timerFraction(200 * MIN, 120 * MIN), 1);
	});

	test("zero duration gives 0", () => {
		assert.equal(timerFraction(1000, 0), 0);
	});
});

describe("timerLevel", () => {
	test("three steps", () => {
		assert.equal(timerLevel(31 * MIN), "normal");
		assert.equal(timerLevel(30 * MIN + 1), "normal");
		assert.equal(timerLevel(30 * MIN), "warning");
		assert.equal(timerLevel(5 * MIN + 1), "warning");
		assert.equal(timerLevel(5 * MIN), "critical");
		assert.equal(timerLevel(0), "critical");
	});
});

describe("alertsCrossed", () => {
	const none = new Set();

	test("no alert without an earlier value (page load)", () => {
		assert.deepEqual(alertsCrossed(null, 29 * MIN, none), []);
		assert.deepEqual(alertsCrossed(null, 4 * MIN, none), []);
	});

	test("downward crossing", () => {
		assert.deepEqual(alertsCrossed(30 * MIN + 500, 30 * MIN, none), [30]);
		assert.deepEqual(alertsCrossed(15 * MIN + 1, 14 * MIN, none), [15]);
		assert.deepEqual(alertsCrossed(5 * MIN + 999, 5 * MIN - 1, none), [5]);
	});

	test("no crossing above, below or between thresholds", () => {
		assert.deepEqual(alertsCrossed(40 * MIN, 39 * MIN, none), []);
		assert.deepEqual(alertsCrossed(29 * MIN, 28 * MIN, none), []);
		assert.deepEqual(alertsCrossed(30 * MIN, 29 * MIN, none), []);
		assert.deepEqual(alertsCrossed(4 * MIN, 0, none), []);
	});

	test("upward move gives nothing", () => {
		assert.deepEqual(alertsCrossed(29 * MIN, 31 * MIN, none), []);
	});

	test("a jump crosses several, largest first", () => {
		assert.deepEqual(alertsCrossed(35 * MIN, 10 * MIN, none), [30, 15]);
		assert.deepEqual(alertsCrossed(35 * MIN, 0, none), [30, 15, 5]);
	});

	test("each threshold fires once", () => {
		assert.deepEqual(alertsCrossed(30 * MIN + 1, 30 * MIN, new Set([30])), []);
		assert.deepEqual(alertsCrossed(35 * MIN, 10 * MIN, new Set([30])), [15]);
	});
});

describe("alertText", () => {
	test("copy", () => {
		assert.equal(alertText(30), "30 minutes remaining.");
		assert.equal(alertText(5), "5 minutes remaining.");
	});
});

describe("endSummary and endDialogLines", () => {
	const numbers = [1, 2, 3, 4, 5, 6, 7, 8, 9];

	test("flagged sorted, not visited in question order", () => {
		const s = endSummary(numbers, [1, 2, 3, 4, 6, 5], [5, 2]);
		assert.deepEqual(s, { flagged: [2, 5], notVisited: [7, 8, 9] });
		assert.deepEqual(endDialogLines(s), [
			"Flagged: 2, 5",
			"Not visited: 7, 8, 9",
		]);
	});

	test("nothing flagged, all visited", () => {
		const s = endSummary(numbers, numbers, []);
		assert.deepEqual(s, { flagged: [], notVisited: [] });
		assert.deepEqual(endDialogLines(s), ["No flagged questions."]);
	});

	test("nothing flagged, some not visited", () => {
		const s = endSummary([1, 2, 3], [1], []);
		assert.deepEqual(endDialogLines(s), [
			"No flagged questions.",
			"Not visited: 2, 3",
		]);
	});

	test("missing lists count as empty", () => {
		assert.deepEqual(endSummary([1, 2], null, undefined), {
			flagged: [],
			notVisited: [1, 2],
		});
	});

	test("numbers outside the exam are ignored", () => {
		assert.deepEqual(endSummary([1, 2], [1, 2], [7, 1]).flagged, [1]);
	});
});

describe("neighbors", () => {
	test("previous and next question number", () => {
		assert.deepEqual(neighbors([1, 2, 3], 2), { prev: 1, next: 3 });
		assert.deepEqual(neighbors([1, 2, 3], 1), { prev: null, next: 2 });
		assert.deepEqual(neighbors([1, 2, 3], 3), { prev: 2, next: null });
		assert.deepEqual(neighbors([4], 4), { prev: null, next: null });
	});

	test("unknown current", () => {
		assert.deepEqual(neighbors([1, 2], 9), { prev: null, next: null });
	});
});

describe("pointsText and questionMeta", () => {
	test("points", () => {
		assert.equal(pointsText(8), "8 points");
		assert.equal(pointsText(1), "1 point");
	});

	test("meta line without an empty domain", () => {
		assert.equal(
			questionMeta(8, "Cluster Hardening"),
			"8 points | Cluster Hardening",
		);
		assert.equal(questionMeta(8, ""), "8 points");
		assert.equal(questionMeta(8, undefined), "8 points");
	});
});

describe("resultView", () => {
	const ok = { ok: true, total: 4, max: 5 };
	const failed = { ok: false, failure: "cluster not reachable" };
	const base = { mode: "practice", result_revealed: false, result: null };

	test("none before the end", () => {
		assert.equal(resultView({ ...base, status: "running" }), "none");
		assert.equal(resultView({ ...base, status: "paused" }), "none");
	});

	test("practice", () => {
		assert.equal(resultView({ ...base, status: "scoring" }), "scoring");
		assert.equal(
			resultView({ ...base, status: "ended", result: ok }),
			"result",
		);
		assert.equal(
			resultView({ ...base, status: "ended", result: failed }),
			"failed",
		);
		assert.equal(resultView({ ...base, status: "ended" }), "scoring");
	});

	test("strict before reveal always shows submitted", () => {
		const strict = { ...base, mode: "strict" };
		assert.equal(resultView({ ...strict, status: "scoring" }), "submitted");
		assert.equal(resultView({ ...strict, status: "ended" }), "submitted");
	});

	test("strict after reveal", () => {
		const strict = { ...base, mode: "strict", result_revealed: true };
		assert.equal(
			resultView({ ...strict, status: "ended", result: ok }),
			"result",
		);
		assert.equal(
			resultView({ ...strict, status: "ended", result: failed }),
			"failed",
		);
		assert.equal(resultView({ ...strict, status: "scoring" }), "scoring");
	});
});

describe("shouldForwardInput", () => {
	test("forwards input of a visible page after the replay", () => {
		assert.equal(shouldForwardInput({ replaying: false, hidden: false }), true);
	});

	test("drops the answers that xterm.js gives while it parses a replay", () => {
		assert.equal(shouldForwardInput({ replaying: true, hidden: false }), false);
	});

	test("drops input of a hidden page", () => {
		assert.equal(shouldForwardInput({ replaying: false, hidden: true }), false);
		assert.equal(shouldForwardInput({ replaying: true, hidden: true }), false);
	});
});

describe("shouldTick", () => {
	test("ticks while the exam runs and the server is connected", () => {
		assert.equal(shouldTick({ status: "running", connected: true }), true);
	});

	test("stops while the connection to the server is lost", () => {
		assert.equal(shouldTick({ status: "running", connected: false }), false);
	});

	test("stands still when the exam does not run", () => {
		for (const status of ["paused", "scoring", "ended"]) {
			assert.equal(shouldTick({ status, connected: true }), false, status);
			assert.equal(shouldTick({ status, connected: false }), false, status);
		}
	});
});

describe("resultSummary", () => {
	test("percentages in the verdict, points in the second line", () => {
		const result = { total: 83, max: 153, threshold: 103, passed: false };
		assert.deepEqual(resultSummary(result, 67), {
			verdict: "FAIL (54% / 67%)",
			points: "Total 83/153 (pass at 103)",
		});
	});

	test("rounds down, so a fail never shows the pass percentage", () => {
		const result = { total: 102, max: 153, threshold: 103, passed: false };
		assert.equal(resultSummary(result, 67).verdict, "FAIL (66% / 67%)");
	});

	test("pass and empty maximum", () => {
		assert.equal(
			resultSummary({ total: 153, max: 153, threshold: 103, passed: true }, 67)
				.verdict,
			"PASS (100% / 67%)",
		);
		assert.equal(
			resultSummary({ total: 0, max: 0, threshold: 0, passed: false }, 67)
				.verdict,
			"FAIL (0% / 67%)",
		);
	});
});

describe("clipboardText", () => {
	test("drops the trailing newlines of a code block", () => {
		assert.equal(clipboardText("kubectl get pods\n"), "kubectl get pods");
		assert.equal(clipboardText("line 1\nline 2\n\n"), "line 1\nline 2");
	});

	test("keeps the text of inline code as is", () => {
		assert.equal(
			clipboardText("minikube ssh -p cks-dojo -n <node>"),
			"minikube ssh -p cks-dojo -n <node>",
		);
		assert.equal(
			clipboardText("-----BEGIN CERTIFICATE-----"),
			"-----BEGIN CERTIFICATE-----",
		);
	});
});
