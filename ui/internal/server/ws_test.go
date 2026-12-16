package server

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

// wsClient reads all messages of a terminal socket in the background.
type wsClient struct {
	conn  *websocket.Conn
	msgs  chan []byte
	errc  chan error // the read error that ended the connection
	first []byte
	out   strings.Builder // live output after the first message
}

func (e *testEnv) dialTerm(t *testing.T, id string) (*websocket.Conn, *http.Response, error) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), waitLimit)
	defer cancel()
	url := "ws" + strings.TrimPrefix(e.base, "http") + "/ws/term/" + id
	return websocket.Dial(ctx, url, &websocket.DialOptions{
		HTTPClient: e.client,
		HTTPHeader: http.Header{"Origin": {e.origin()}},
	})
}

// connect dials terminal id and reads the first message (the replay).
func (e *testEnv) connect(t *testing.T, id int) *wsClient {
	t.Helper()
	conn, resp, err := e.dialTerm(t, strconv.Itoa(id))
	if err != nil {
		code := 0
		if resp != nil {
			code = resp.StatusCode
		}
		t.Fatalf("dial terminal %d: %v (code %d)", id, err, code)
	}
	t.Cleanup(func() { _ = conn.CloseNow() })
	c := &wsClient{conn: conn, msgs: make(chan []byte, 4096), errc: make(chan error, 1)}
	go func() {
		defer close(c.msgs)
		for {
			typ, data, err := conn.Read(context.Background())
			if err != nil {
				c.errc <- err
				return
			}
			if typ != websocket.MessageBinary {
				c.errc <- nil
				t.Errorf("message type %v", typ)
				return
			}
			c.msgs <- data
		}
	}()
	select {
	case first, ok := <-c.msgs:
		if !ok {
			t.Fatalf("socket closed before the replay: %v", <-c.errc)
		}
		c.first = first
	case <-time.After(waitLimit):
		t.Fatal("no replay message")
	}
	return c
}

// waitFor reads live output until it holds marker. It returns all live
// output so far.
func (c *wsClient) waitFor(t *testing.T, marker string) string {
	t.Helper()
	deadline := time.After(waitLimit)
	for !strings.Contains(c.out.String(), marker) {
		select {
		case m, ok := <-c.msgs:
			if !ok {
				t.Fatalf("socket closed before %q: %v; output %q", marker, <-c.errc, c.out.String())
			}
			c.out.Write(m)
		case <-deadline:
			t.Fatalf("no %q in %q", marker, c.out.String())
		}
	}
	return c.out.String()
}

// drain reads live output for d and returns all live output so far.
func (c *wsClient) drain(d time.Duration) string {
	deadline := time.After(d)
	for {
		select {
		case m, ok := <-c.msgs:
			if !ok {
				return c.out.String()
			}
			c.out.Write(m)
		case <-deadline:
			return c.out.String()
		}
	}
}

func (c *wsClient) send(t *testing.T, s string) {
	t.Helper()
	if err := c.conn.Write(context.Background(), websocket.MessageBinary, []byte(s)); err != nil {
		t.Fatal(err)
	}
}

func (c *wsClient) sendText(t *testing.T, s string) {
	t.Helper()
	if err := c.conn.Write(context.Background(), websocket.MessageText, []byte(s)); err != nil {
		t.Fatal(err)
	}
}

// closeStatus waits for the socket to end and returns the close status.
func (c *wsClient) closeStatus(t *testing.T) (websocket.StatusCode, string) {
	t.Helper()
	deadline := time.After(waitLimit)
	for {
		select {
		case _, ok := <-c.msgs:
			if !ok {
				err := <-c.errc
				var ce websocket.CloseError
				if !errors.As(err, &ce) {
					t.Fatalf("socket ended without a close frame: %v", err)
				}
				return ce.Code, ce.Reason
			}
		case <-deadline:
			t.Fatal("socket did not close")
		}
	}
}

func TestWebSocketEchoAndResize(t *testing.T) {
	e := newEnv(t, envOpts{})
	c := e.connect(t, 1)
	c.send(t, "echo ws-$((2+3))\n")
	c.waitFor(t, "ws-5")

	c.sendText(t, `{"type":"resize","cols":120,"rows":30}`)
	c.send(t, "stty size\n")
	c.waitFor(t, "30 120")
}

func TestWebSocketResizeIgnoresBadMessages(t *testing.T) {
	e := newEnv(t, envOpts{})
	c := e.connect(t, 1)
	c.sendText(t, `{"type":"resize","cols":100,"rows":40}`)
	for _, msg := range []string{
		`{"type":"resize","cols":0,"rows":30}`,
		`{"type":"resize","cols":120,"rows":1001}`,
		`{"type":"resize","cols":-5,"rows":30}`,
		`{"type":"other","cols":120,"rows":30}`,
		`not json`,
		`{"type":"resize","cols":"120","rows":30}`,
	} {
		c.sendText(t, msg)
	}
	c.send(t, "stty size\n")
	c.waitFor(t, "40 100")
}

func TestWebSocketReplay(t *testing.T) {
	e := newEnv(t, envOpts{})
	c := e.connect(t, 1)
	c.send(t, "echo replay-$((40+2))\n")
	c.waitFor(t, "replay-42")
	_ = c.conn.Close(websocket.StatusNormalClosure, "")

	c2 := e.connect(t, 1)
	if n := strings.Count(string(c2.first), "replay-42"); n != 1 {
		t.Fatalf("replay holds the output %d times: %q", n, c2.first)
	}
	c2.send(t, "echo after-$((1+1))\n")
	out := c2.waitFor(t, "after-2")
	if strings.Contains(out, "replay-42") {
		t.Fatalf("live output repeats the replay: %q", out)
	}
}

func TestWebSocketReplayFirstMessageWhenEmpty(t *testing.T) {
	e := newEnv(t, envOpts{})
	id := decodeState(t, e.mustDo(t, 200, "POST", "/api/terminals", `{}`)).Created
	// Attach at once: the shell may not have printed anything yet. The first
	// message is the replay in any case, so the client can rely on it.
	c := e.connect(t, id)
	c.send(t, "echo fresh-$((3+3))\n")
	c.waitFor(t, "fresh-6")
}

func TestWebSocketInputBlockedWhenPaused(t *testing.T) {
	e := newEnv(t, envOpts{})
	c := e.connect(t, 1)
	c.send(t, "echo ready-$((1+1))\n")
	c.waitFor(t, "ready-2")

	e.mustDo(t, 200, "POST", "/api/pause", `{}`)
	c.send(t, "echo paused-$((3+4))\n")
	if out := c.drain(300 * time.Millisecond); strings.Contains(out, "paused-") {
		t.Fatalf("input reached the shell while paused: %q", out)
	}

	e.mustDo(t, 200, "POST", "/api/resume", `{}`)
	c.send(t, "echo resumed-$((5+6))\n")
	out := c.waitFor(t, "resumed-11")
	if strings.Contains(out, "paused-") {
		t.Fatalf("paused input reached the shell: %q", out)
	}
}

func TestWebSocketUnknownTerminal(t *testing.T) {
	e := newEnv(t, envOpts{})
	for _, c := range []struct {
		id   string
		code int
	}{{"99", 404}, {"0", 404}, {"abc", 400}} {
		conn, resp, err := e.dialTerm(t, c.id)
		if err == nil {
			_ = conn.CloseNow()
			t.Fatalf("%s: upgrade succeeded", c.id)
		}
		if resp == nil || resp.StatusCode != c.code {
			t.Fatalf("%s: resp %v, err %v", c.id, resp, err)
		}
	}
}

// When the live channel closes (here: the terminal is closed), the server
// closes the socket with 1013, so the client reconnects for a fresh replay.
func TestWebSocketClosesWithTryAgainLater(t *testing.T) {
	e := newEnv(t, envOpts{})
	id := decodeState(t, e.mustDo(t, 200, "POST", "/api/terminals", `{}`)).Created
	c := e.connect(t, id)
	e.mustDo(t, 200, "DELETE", "/api/terminals/"+strconv.Itoa(id), "")
	code, reason := c.closeStatus(t)
	if code != websocket.StatusTryAgainLater || reason != "resync" {
		t.Fatalf("close %d %q", code, reason)
	}
}

func TestWebSocketMessageLimit(t *testing.T) {
	e := newEnv(t, envOpts{})
	c := e.connect(t, 1)
	_ = c.conn.Write(context.Background(), websocket.MessageText, make([]byte, 1<<20+1))
	if code, _ := c.closeStatus(t); code != websocket.StatusMessageTooBig {
		t.Fatalf("close %d", code)
	}
}

func TestWebSocketForeignOrigin(t *testing.T) {
	e := newEnv(t, envOpts{})
	ctx, cancel := context.WithTimeout(context.Background(), waitLimit)
	defer cancel()
	url := "ws" + strings.TrimPrefix(e.base, "http") + "/ws/term/1"
	conn, resp, err := websocket.Dial(ctx, url, &websocket.DialOptions{
		HTTPClient: e.client,
		HTTPHeader: http.Header{"Origin": {"http://evil.example"}},
	})
	if err == nil {
		_ = conn.CloseNow()
		t.Fatal("upgrade with a foreign Origin succeeded")
	}
	if resp == nil || resp.StatusCode != 403 {
		t.Fatalf("resp %v err %v", resp, err)
	}
}
