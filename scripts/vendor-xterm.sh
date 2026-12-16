#!/bin/bash
# Vendor xterm.js and its fit addon into ui/web/vendor/xterm.
#
# Usage: scripts/vendor-xterm.sh <xterm-version> <fit-version>
# Example: scripts/vendor-xterm.sh 6.0.0 0.11.0
#
# Needs npm and network access. Writes VERSIONS with both package versions
# and the SHA-256 of each vendored code file. Commit the result.
set -euo pipefail

if [ "$#" -ne 2 ]; then
	echo "Usage: $0 <xterm-version> <fit-version>" >&2
	exit 2
fi
xterm_version="$1"
fit_version="$2"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="$repo_root/ui/web/vendor/xterm"

sha256() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d ' ' -f 1
	else
		shasum -a 256 "$1" | cut -d ' ' -f 1
	fi
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Unpack each package into its own directory.
unpack() {
	local spec="$1" dir="$2" tarball
	tarball="$(cd "$tmp" && npm pack --silent "$spec")"
	mkdir -p "$tmp/$dir"
	tar -xzf "$tmp/$tarball" -C "$tmp/$dir"
}
unpack "@xterm/xterm@$xterm_version" xterm
unpack "@xterm/addon-fit@$fit_version" fit

rm -rf "$dest"
mkdir -p "$dest"
cp "$tmp/xterm/package/lib/xterm.js" "$dest/xterm.js"
cp "$tmp/xterm/package/css/xterm.css" "$dest/xterm.css"
cp "$tmp/fit/package/lib/addon-fit.js" "$dest/addon-fit.js"
cp "$tmp/xterm/package/LICENSE" "$dest/LICENSE"
# The addon names other copyright holders, so its license is kept as well.
cp "$tmp/fit/package/LICENSE" "$dest/LICENSE.addon-fit"

{
	echo "@xterm/xterm $xterm_version"
	echo "@xterm/addon-fit $fit_version"
	for f in xterm.js xterm.css addon-fit.js; do
		echo "$(sha256 "$dest/$f")  $f"
	done
} >"$dest/VERSIONS"

echo "Vendored @xterm/xterm $xterm_version and @xterm/addon-fit $fit_version into $dest"
