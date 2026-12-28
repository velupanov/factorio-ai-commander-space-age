package main

import (
	"context"
	"strings"
	"testing"
	"time"
)

func TestVoiceStaysLocalUntilReviewed(t *testing.T) {
	var v voice
	defer v.close()
	recordings := make(chan string, 3)
	mock := func(ctx context.Context, listen bool, text string) string {
		if listen {
			recordings <- "dictation"
			return "approve"
		}
		recordings <- text
		return ""
	}
	poll := []byte(`{"cmd":"poll","session":"abc","args":{"voice":{"id":"3","draft":"injected"}}}`)
	if raw, ok := v.request(poll); !ok || strings.Contains(string(raw), "injected") {
		t.Fatal("remote dictation accepted")
	}
	secret := []byte(`{"ok":true,"data":{"session":"abc","listen":"3","speak":"local-only","event":{"question":"help"}}}`)
	for i := 0; i < 2; i++ {
		out := string(v.response(secret, mock))
		if strings.Contains(out, "listen") || strings.Contains(out, "local-only") || !strings.Contains(out, "help") {
			t.Fatal(out)
		}
	}
	select {
	case got := <-recordings:
		if got != "dictation" {
			t.Fatal(got)
		}
	case <-time.After(time.Second):
		t.Fatal("mic did not start")
	}
	for i := 0; i < 100 && len(v.done) == 0; i++ {
		time.Sleep(time.Millisecond)
	}
	raw, _ := v.request(poll)
	if !strings.Contains(string(raw), `"draft":"approve"`) || !strings.Contains(string(raw), `"cmd":"poll"`) {
		t.Fatal(string(raw))
	}
	raw, _ = v.request(poll)
	if strings.Contains(string(raw), "approve") {
		t.Fatal("duplicate draft")
	}
	out := v.response([]byte(`{"ok":true,"data":{"session":"abc","speak":"Text with $ and quotes'"}}`), mock)
	if strings.Contains(string(out), "speak") {
		t.Fatal(string(out))
	}
	select {
	case got := <-recordings:
		if got != "Text with $ and quotes'" {
			t.Fatal(got)
		}
	case <-time.After(time.Second):
		t.Fatal("speech did not start")
	}
}

func TestClearAbortsAudio(t *testing.T) {
	var v voice
	defer v.close()
	cancelled := make(chan struct{})
	mock := func(ctx context.Context, listen bool, text string) string {
		<-ctx.Done()
		close(cancelled)
		return "old"
	}
	v.response([]byte(`{"ok":true,"data":{"session":"abc","listen":"15"}}`), mock)
	v.response([]byte(`{"ok":true,"data":{"session":"new"}}`), mock)
	select {
	case <-cancelled:
	case <-time.After(time.Second):
		t.Fatal("clear did not stop microphone")
	}
	if v.done != nil || v.listening != "" {
		t.Fatal("stale voice state")
	}
}
