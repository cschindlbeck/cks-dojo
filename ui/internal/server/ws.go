package server

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"time"

	"github.com/coder/websocket"
)

const (
	wsReadLimit = 1 << 20
	maxTermSize = 1000
)

// resizeMsg is the only text message a terminal client sends.
type resizeMsg struct {
	Type string `json:"type"`
	Cols int    `json:"cols"`
	Rows int    `json:"rows"`
}

// handleTerm connects a WebSocket to a terminal. The first message is the
// scrollback (also when empty), then each live chunk is one binary message.
// Client binary messages are input, client text messages are resize
// requests. When the live channel closes, the socket closes with 1013, so
// the client reconnects and gets a fresh replay.
func (s *server) handleTerm(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "terminal id must be an integer")
		return
	}
	replay, live, detach, err := s.d.Terms.Attach(id)
	if err != nil {
		writeError(w, statusOf(err), err.Error())
		return
	}
	defer detach()

	// Server-wide timeouts must not end a long-lived socket.
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Time{})
	_ = rc.SetWriteDeadline(time.Time{})

	// The library's own Origin check stays on (no InsecureSkipVerify).
	conn, err := websocket.Accept(w, r, nil)
	if err != nil {
		return // Accept has written the error answer
	}
	defer func() { _ = conn.CloseNow() }()
	conn.SetReadLimit(wsReadLimit)

	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	writerDone := make(chan struct{})
	go func() {
		defer close(writerDone)
		defer cancel() // a failed write also ends the read loop
		writeOutput(ctx, conn, replay, live)
	}()

	s.readInput(ctx, conn, id)
	cancel()
	<-writerDone
}

// writeOutput sends the replay, then forwards live chunks unchanged.
func writeOutput(ctx context.Context, conn *websocket.Conn, replay []byte, live <-chan []byte) {
	if conn.Write(ctx, websocket.MessageBinary, replay) != nil {
		return
	}
	for {
		select {
		case <-ctx.Done():
			return
		case chunk, ok := <-live:
			if !ok {
				_ = conn.Close(websocket.StatusTryAgainLater, "resync")
				return
			}
			if conn.Write(ctx, websocket.MessageBinary, chunk) != nil {
				return
			}
		}
	}
}

// readInput handles client messages until the socket or ctx ends. The term
// manager drops input while the session blocks it.
func (s *server) readInput(ctx context.Context, conn *websocket.Conn, id int) {
	for {
		typ, data, err := conn.Read(ctx)
		if err != nil {
			return
		}
		switch typ {
		case websocket.MessageBinary:
			// A closed terminal also closes the live channel, and the
			// writer then ends the socket. Restart errors go to the output.
			_ = s.d.Terms.Write(id, data)
		case websocket.MessageText:
			var m resizeMsg
			if json.Unmarshal(data, &m) != nil || m.Type != "resize" ||
				m.Cols < 1 || m.Cols > maxTermSize || m.Rows < 1 || m.Rows > maxTermSize {
				continue
			}
			_ = s.d.Terms.Resize(id, uint16(m.Cols), uint16(m.Rows))
		}
	}
}
