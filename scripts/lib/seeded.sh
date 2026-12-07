#!/bin/bash
# Records which files in exam/course/ setup creates, so the menu can tell
# them from answer files. An edited seed file no longer matches its record.

SEEDED_LIST="$REPO_ROOT/exam/course/.seeded"

# seeded_sum FILE: prints "<crc> <size>" of the content.
seeded_sum() {
	cksum <"$1" | awk '{print $1, $2}'
}

# mark_seeded REL_PATH: call after setup wrote exam/course/REL_PATH.
mark_seeded() {
	local rel="$1" tmp
	tmp=$(mktemp)
	{
		awk -v r="$rel" '$3 != r' "$SEEDED_LIST" 2>/dev/null || true
		echo "$(seeded_sum "$REPO_ROOT/exam/course/$rel") $rel"
	} >"$tmp"
	mv "$tmp" "$SEEDED_LIST"
}
