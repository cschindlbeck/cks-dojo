// Copy buttons for the code in the question body. A button shows while the
// pointer is on the code or the button has the keyboard focus.

import { showNotice } from "./dialogs.js";
import { clipboardText } from "./logic.js";

const COPIED_MS = 1500;
const ICON_COPY =
	"M5.5 5.5V3a1.5 1.5 0 0 1 1.5-1.5h6A1.5 1.5 0 0 1 14.5 3v6a1.5 1.5 0 0 1-1.5 1.5h-2.5M3 5.5h6A1.5 1.5 0 0 1 10.5 7v6A1.5 1.5 0 0 1 9 14.5H3A1.5 1.5 0 0 1 1.5 13V7A1.5 1.5 0 0 1 3 5.5z";
const ICON_COPIED = "M2.5 8.5l3.5 3.5 7.5-8";

function setLabel(button, text) {
	button.title = text;
	button.setAttribute("aria-label", text);
}

function copyButton(source) {
	const button = document.createElement("button");
	button.type = "button";
	button.className = "copy-button";
	setLabel(button, "Copy to clipboard");

	// The HTML parser puts the svg into its namespace.
	button.innerHTML =
		'<svg viewBox="0 0 16 16" aria-hidden="true"><path></path></svg>';
	const path = button.querySelector("path");
	path.setAttribute("d", ICON_COPY);

	let timer = 0;
	button.addEventListener("click", async () => {
		try {
			await navigator.clipboard.writeText(clipboardText(source.textContent));
		} catch (err) {
			showNotice(`Could not copy to the clipboard: ${err.message}`);
			return;
		}
		button.classList.add("is-copied");
		path.setAttribute("d", ICON_COPIED);
		setLabel(button, "Copied");
		clearTimeout(timer);
		timer = setTimeout(() => {
			button.classList.remove("is-copied");
			path.setAttribute("d", ICON_COPY);
			setLabel(button, "Copy to clipboard");
		}, COPIED_MS);
	});
	return button;
}

// addCopyButtons gives each code block and each inline code in root a copy
// button. Code in a link gets none: a button must not be inside a link.
export function addCopyButtons(root) {
	for (const pre of root.querySelectorAll("pre")) {
		const wrap = document.createElement("div");
		wrap.className = "copyable copyable-block";
		pre.replaceWith(wrap);
		wrap.append(pre, copyButton(pre));
	}
	for (const code of root.querySelectorAll("code")) {
		if (code.closest("pre, a")) {
			continue;
		}
		const wrap = document.createElement("span");
		wrap.className = "copyable copyable-inline";
		code.replaceWith(wrap);
		wrap.append(code, copyButton(code));
	}
}
