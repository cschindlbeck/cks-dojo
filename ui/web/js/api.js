// JSON calls that change the session. Each successful answer is the new
// state: it goes into the store and is returned.

import { store } from "./main.js";

async function send(method, path, body) {
	const init = { method, headers: { "Content-Type": "application/json" } };
	if (body !== undefined) {
		init.body = JSON.stringify(body);
	}
	const res = await fetch(path, init);
	const text = await res.text();
	let data = null;
	try {
		data = JSON.parse(text);
	} catch {
		// Not JSON, for example the plain-text 403 of the security checks.
	}
	if (!res.ok) {
		const message = typeof data?.error === "string" ? data.error : text.trim();
		throw new Error(message || `${method} ${path} answered ${res.status}`);
	}
	if (data === null || typeof data !== "object") {
		throw new Error(`${method} ${path} gave an invalid answer`);
	}
	store.setState(data);
	return data;
}

// post sends body as JSON. On an error status it throws an Error with the
// server's error text.
export function post(path, body = {}) {
	return send("POST", path, body);
}

// del sends a DELETE without a body. Errors as for post.
export function del(path) {
	return send("DELETE", path);
}
