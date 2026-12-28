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
				local.WriteToUDP([]byte(fmt.Sprintf("FC1 %s 2 2\n\"data\":\"工厂\"}", id)), addr)
			}
		}
		got <- ""
	}()
	reply, err := callGame(game, []byte("{}"), 120*time.Millisecond)
	if err != nil || string(reply) != "{\"ok\":true,\"data\":\"工厂\"}" {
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
