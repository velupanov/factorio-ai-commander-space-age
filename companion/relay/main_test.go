package main

import (
	"fmt"
	"net"
	"strings"
	"testing"
	"time"
)

func sockets(t *testing.T) (*net.UDPConn, *net.UDPConn) {
	t.Helper()
	local, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	game, err := net.DialUDP("udp4", nil, local.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { local.Close(); game.Close() })
	return local, game
}

func TestRetryAndPull(t *testing.T) {
	local, game := sockets(t)
	got := make(chan string, 1)
	go func() {
		buf := make([]byte, 65535)
		var first string
		for i := 0; i < 3; i++ {
			local.SetReadDeadline(time.Now().Add(2 * time.Second))
			n, addr, err := local.ReadFromUDP(buf)
			if err != nil {
				got <- "did not receive expected traffic"
				return
			}
			text := string(buf[:n])
			if i == 0 {
				first = text
				continue
			}
			id := strings.Fields(first)[1]
			if i == 1 {
				if text != first {
					got <- "id changed after dropped packet"
					return
				}
				local.WriteToUDP([]byte("FC1 abc 1 1\n{}"), addr)
				local.WriteToUDP([]byte(fmt.Sprintf("FC1 %s 1 2\n{\"ok\":true,", id)), addr)
			} else {
				if text != "FC1 "+id+" 2\n" {
					got <- "invalid pull"
					return
				}
				local.WriteToUDP([]byte(fmt.Sprintf("FC1 %s 2 2\n\"data\":\"⚙\"}", id)), addr)
			}
		}
		got <- ""
	}()
	reply, err := callGame(game, []byte("{}"), 120*time.Millisecond)
	if err != nil || string(reply) != "{\"ok\":true,\"data\":\"⚙\"}" {
		t.Fatalf("bad reply %s (%v)", reply, err)
	}
	if failure := <-got; failure != "" {
		t.Fatal(failure)
	}
}

func TestBadInputAndPause(t *testing.T) {
	_, game := sockets(t)
	for _, req := range []string{"not json", strings.Repeat(" ", maxCommand) + "{}"} {
		if _, err := callGame(game, []byte(req), time.Second); err == nil || err == errNoReply {
			t.Fatal("did not reject bad request locally")
		}
	}
	if _, err := callGame(game, []byte("{}"), 15*time.Millisecond); err != errNoReply {
		t.Fatal("missing pause timeout")
	}
}

// A long non-ASCII question may be much larger than the old 65-packet ceiling.
func TestLongGameMessage(t *testing.T) {
	local, game := sockets(t)
	// macOS test hosts can have a 9216-byte UDP send limit.
	const count = 480
	piece := strings.Repeat("⚙", 2600)
	done := make(chan error, 1)
	go func() {
		buf := make([]byte, 65535)
		for i := 1; i <= count; i++ {
			local.SetReadDeadline(time.Now().Add(4 * time.Second))
			n, addr, err := local.ReadFromUDP(buf)
			if err != nil {
				done <- err
				return
			}
			fields := strings.Fields(string(buf[:n]))
			if len(fields) < 3 || fields[2] != fmt.Sprint(i) {
				done <- fmt.Errorf("wrong packet index")
				return
			}
			body := piece
			if i == 1 {
				body = `{"ok":true,"data":"` + body
			}
			if i == count {
				body += `"}`
			}
			if _, err = local.WriteToUDP([]byte(fmt.Sprintf("FC1 %s %d %d\n%s", fields[1], i, count, body)), addr); err != nil {
				done <- err
				return
			}
		}
		done <- nil
	}()
	reply, err := callGame(game, []byte("{}"), 2*time.Second)
	if err != nil || string(reply) != `{"ok":true,"data":"`+strings.Repeat(piece, count)+`"}` {
		t.Fatal("long reply mismatch", err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestMapTimeout(t *testing.T) {
	normal := 650 * time.Millisecond
	if firstReplyTimeout([]byte(`{"cmd":"map_search"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"goal_plan"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"task_targets"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"revise_task"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"recipe_catalog"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"turret_scan"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"map_pin"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"map_pins"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"answer_status"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"preview_redesign"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"preview_freight"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"ghost_search"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"defense_scan"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"rail_overview"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"factory_lookup"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"propose_tasks"}`), normal) != 15*time.Second ||
		firstReplyTimeout([]byte(`{"cmd":"poll"}`), normal) != normal {
		t.Fatal("expected longer timeout only for broad scans")
	}
}
