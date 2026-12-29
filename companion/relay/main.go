// FactoryBridge connects one fixed localhost Factorio UDP port to a paired Mac.
// It has no model credentials, remote command execution, discovery or update service.
package main

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const maxCommand = 48000
const maxParts = 1400

var errNoReply = errors.New("no Factorio reply")

// One in-flight command per socket. Retries reuse both identifier and source port.
func callGame(game *net.UDPConn, request []byte, timeout time.Duration) ([]byte, error) {
	if len(request) > maxCommand || !json.Valid(request) {
		return nil, errors.New("invalid request")
	}
	random := [16]byte{}
	if _, err := rand.Read(random[:]); err != nil {
		return nil, err
	}
	id := hex.EncodeToString(random[:])
	buf := make([]byte, 65535)
	var result []byte
	total := 1
	deadline := time.Now().Add(120 * time.Second)
	for part := 1; part <= total; part++ {
		msg := fmt.Appendf(nil, "FC1 %s %d\n", id, part)
		if part == 1 {
			msg = append(msg, request...)
		}
		ok := false
		for retry := 0; retry < 3 && !ok; retry++ {
			wait := timeout
			if part == 1 && len(request) < 2048 {
				wait = firstReplyTimeout(request, timeout)
			}
			end := time.Now().Add(wait)
			if end.After(deadline) {
				end = deadline
			}
			if err := game.SetDeadline(end); err != nil {
				return nil, err
			}
			if _, err := game.Write(msg); err != nil {
				return nil, errNoReply
			}
			for {
				n, err := game.Read(buf)
				if err != nil {
					break
				}
				head, body, found := bytes.Cut(buf[:n], []byte{'\n'})
				if !found || len(head) > 60 || len(body) > maxCommand {
					continue
				}
				var got string
				var index, count int
				_, err = fmt.Sscanf(string(head), "FC1 %s %d %d", &got, &index, &count)
				if err != nil || got != id || index != part || count < part || count > maxParts || (part > 1 && count != total) {
					continue
				}
				total = count
				result = append(result, body...)
				ok = true
				break
			}
		}
		if !ok {
			return nil, errNoReply
		}
	}
	var compact bytes.Buffer
	if err := json.Compact(&compact, result); err != nil {
		return nil, errors.New("invalid game reply")
	}
	return compact.Bytes(), nil
}

// Full-surface queries on a large factory can span several seconds of wall time.
// Keep the usual short timeout for polling, missing games and individual fragments.
func firstReplyTimeout(request []byte, normal time.Duration) time.Duration {
	var msg struct {
		Cmd string `json:"cmd"`
	}
	if json.Unmarshal(request, &msg) == nil {
		switch msg.Cmd {
		case "route_status", "route_via", "route_choice", "goal_plan", "task_targets", "revise_task", "recipe_catalog", "turret_scan", "map_pins", "map_pin", "answer_status", "layout_part", "circuit_scan", "circuit_preview", "blueprint_parts", "robot_survey", "robot_preview", "blueprint_inspect", "blueprint_preview", "preview_freight", "rail_overview", "defense_scan", "ghost_search", "factory_lookup", "map_search", "map_chunks", "map_area", "world", "statistics", "power", "repair_sites", "preview_redesign", "preview_optimization", "propose", "propose_tasks":
			return 15 * time.Second
		}
	}
	return normal
}

func relay(conn net.Conn, game *net.UDPConn) error {
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, maxCommand+2), maxCommand+2)
	connected := false
	var v voice
	defer v.close()
	for {
		if err := conn.SetReadDeadline(time.Now().Add(15 * time.Minute)); err != nil {
			return err
		}
		if !scanner.Scan() {
			return scanner.Err()
		}
		request, poll := v.request(scanner.Bytes())
		reply, err := callGame(game, request, 650*time.Millisecond)
		if poll && err == nil {
			reply = v.response(reply, localSpeech)
		}
		if err != nil {
			if connected {
				log.Print("Waiting for Factorio. Keep the game unpaused.")
			}
			connected = false
			v.close()
			reply = []byte("{\"ok\":false,\"unavailable\":true}")
		} else if !connected {
			log.Print("Factorio responded.")
			connected = true
		}
		if err := conn.SetWriteDeadline(time.Now().Add(10 * time.Second)); err != nil {
			return err
		}
		if _, err := conn.Write(append(reply, '\n')); err != nil {
			return err
		}
	}
}

func pairing(dir string) (string, *tls.Config, error) {
	path := func(file string) string { return filepath.Join(dir, file) }
	addr, err := os.ReadFile(path("mac.txt"))
	if err != nil {
		return "", nil, err
	}
	roots := x509.NewCertPool()
	pem, err := os.ReadFile(path("ca.pem"))
	if err != nil || !roots.AppendCertsFromPEM(pem) {
		return "", nil, errors.New("invalid pairing CA")
	}
	client, err := tls.LoadX509KeyPair(path("client.pem"), path("client.key"))
	if err != nil {
		return "", nil, err
	}
	return strings.TrimSpace(string(addr)), &tls.Config{
		ServerName: "factorio-mac", RootCAs: roots, Certificates: []tls.Certificate{client}, MinVersion: tls.VersionTLS13,
	}, nil
}

func main() {
	exe, err := os.Executable()
	if err != nil {
		log.Fatal(err)
	}
	dir := flag.String("pair", filepath.Join(filepath.Dir(exe), "pair"), "private pairing directory")
	port := flag.Int("udp", 27200, "Factorio --enable-lua-udp port")
	flag.Parse()
	addr, config, err := pairing(*dir)
	if err != nil {
		log.Fatal("Cannot read pairing folder. Extract the private package first. ", err)
	}
	game, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: *port})
	if err != nil {
		log.Fatal(err)
	}
	defer game.Close()
	dialer := &net.Dialer{Timeout: 8 * time.Second, KeepAlive: 30 * time.Second}
	log.Printf("Start Factorio with --enable-lua-udp %d and type /fai-link once per load.", *port)
	for {
		conn, err := tls.DialWithDialer(dialer, "tcp", addr, config)
		if err == nil {
			log.Print("Mac connected. Waiting for the game.")
			_ = relay(conn, game)
			conn.Close()
			log.Print("Mac disconnected. Reconnecting.")
		} else {
			log.Print("Cannot connect to paired Mac. Check the private network, certificates and Mac gateway.")
		}
		time.Sleep(4 * time.Second)
	}
}
