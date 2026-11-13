package main

import (
	"fmt"
	"os"
)

func main() {
	fmt.Fprintln(os.Stderr, "usage: cks-dojo-ui <exam-number>")
	os.Exit(2)
}
