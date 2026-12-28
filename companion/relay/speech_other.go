//go:build !windows

package main

import "context"

func localSpeech(context.Context, bool, string) string { return "" }
