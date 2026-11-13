// Package web embeds the static files of the exam UI.
package web

import "embed"

// FS holds the embedded UI files.
//
//go:embed index.html app.css js vendor
var FS embed.FS
