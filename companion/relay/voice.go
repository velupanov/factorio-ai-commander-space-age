package main

import (
	"context"
	"encoding/json"
	"time"
)

// Speech is a local side channel. The Mac never receives audio, drafts or voice controls.
type draft struct {
	ID   string `json:"id"`
	Text string `json:"draft"`
}
type voice struct {
	session, listening   string
	done                 chan draft
	stopMic, stopSpeaker context.CancelFunc
}

func (v *voice) close() {
	if v.stopMic != nil {
		v.stopMic()
	}
	if v.stopSpeaker != nil {
		v.stopSpeaker()
	}
	*v = voice{}
}

func (v *voice) request(raw []byte) ([]byte, bool) {
	var msg struct {
		Cmd     string           `json:"cmd"`
		Session string           `json:"session"`
		Args    map[string]draft `json:"args"`
	}
	var header struct {
		Cmd     string `json:"cmd"`
		Session string `json:"session"`
	}
	if json.Unmarshal(raw, &header) != nil || header.Cmd != "poll" {
		return raw, false
	}
	msg.Cmd, msg.Session, msg.Args = "poll", header.Session, map[string]draft{}
	if v.session == header.Session {
		select {
		case d := <-v.done:
			if d.ID == v.listening {
				msg.Args["voice"] = d
			}
		default:
		}
	}
	clean, _ := json.Marshal(msg)
	return clean, true
}

func (v *voice) response(raw []byte, run func(context.Context, bool, string) string) []byte {
	var msg struct {
		OK   bool                       `json:"ok"`
		Data map[string]json.RawMessage `json:"data"`
	}
	if json.Unmarshal(raw, &msg) != nil || !msg.OK || msg.Data == nil {
		return raw
	}
	var session, listen, speak string
	json.Unmarshal(msg.Data["session"], &session)
	json.Unmarshal(msg.Data["listen"], &listen)
	json.Unmarshal(msg.Data["speak"], &speak)
	if session != v.session {
		v.close()
		v.session = session
	}
	if listen != v.listening {
		if v.stopMic != nil {
			v.stopMic()
		}
		v.listening = listen
		v.done = nil
		if listen != "" && session != "" {
			if v.stopSpeaker != nil {
				v.stopSpeaker()
			}
			done := make(chan draft, 1)
			v.done = done
			ctx, cancel := context.WithTimeout(context.Background(), 18*time.Second)
			v.stopMic = cancel
			go func() { defer cancel(); done <- draft{listen, run(ctx, true, "")} }()
		}
	}
	if _, ok := msg.Data["speak"]; ok {
		if v.stopSpeaker != nil {
			v.stopSpeaker()
		}
		if listen == "" && session != "" && speak != "" && len(speak) <= 2000 {
			ctx, cancel := context.WithTimeout(context.Background(), 80*time.Second)
			v.stopSpeaker = cancel
			go func() { defer cancel(); run(ctx, false, speak) }()
		}
	}
	delete(msg.Data, "listen")
	delete(msg.Data, "speak")
	clean, _ := json.Marshal(msg)
	return clean
}
