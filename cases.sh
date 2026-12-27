#!/usr/bin/env bash
# real binary, file provider plus a fake consul catalog that asks for reloads; cases run in parallel
set -u
W=$(mktemp -d); trap 'kill $(cat "$W"/*.pid 2>/dev/null) 2>/dev/null' EXIT
(cd app && go build -o "$W/reproxy" .) || exit 1
cat > "$W/srv.py" <<'P'
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        n = "c" + open(sys.argv[2]).read().strip()
        tags = ["reproxy.enabled=true", "reproxy.route=^/" + n + "/(.*)"]
        if self.path == "/v1/catalog/services": b = {n: tags}
        elif self.path.startswith("/v1/catalog/service/"):
            b = [{"ServiceID": n, "ServiceName": n, "ServiceAddress": "127.0.0.1", "ServicePort": 1, "ServiceTags": tags}]
        else: b = "backend " + self.path
        b = json.dumps(b).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
P
code() { curl -s -o /dev/null -m 2 -w '%{http_code}' "http://127.0.0.1:$P/svc"; }
until_code() { local e=$((SECONDS+$2)); while [ $SECONDS -lt $e ]; do [ "$(code)" = "$1" ] && return 0; sleep .2; done; return 1; }
reloads() { grep -c 'new update event received' "$D/log"; }
good() { printf 'default:\n  - {route: "^/svc", dest: "http://127.0.0.1:%s/ok"}\n' "$((P+1))"; }
other() { echo $(( $(cat "$D/n") + 1 )) > "$D/n"; }          # the other provider asks for a reload
start() { # interval
  echo 1 > "$D/n"; python3 "$W/srv.py" $((P+1)) "$D/n" & echo $! > "$W/$P.a.pid"
  "$W/reproxy" --dbg --listen=127.0.0.1:$P --file.enabled --file.name="$D/c.yml" --file.interval="$1" --file.delay=200ms \
    $([ -n "${SOLO:-}" ] || echo "--consul-catalog.enabled --consul-catalog.address=http://127.0.0.1:$((P+1))") > "$D/log" 2>&1 & echo $! > "$W/$P.b.pid"; }
lost() { until_code 502 15 && echo -n "routes lost, " || echo -n "routes kept, "; }
back() { until_code 200 15 && echo "then back" || echo "still out 15s after the file is back"; }
idle() { sleep 8; a=$(reloads); sleep 12; echo "$(( $(reloads) - a )) reloads in 12s"; }
begin() { good > "$D/c.yml"; touch -d '2026-01-01 10:00' "$D/c.yml"; start "${1:-1s}"; until_code 200 20 || echo -n "NOT READY "; sleep 1.5; }

c1() { begin; good | sed 's#/ok#/new#' > "$D/c.yml"; sleep 5; curl -s "http://127.0.0.1:$P/svc"; echo; }
c2() { begin; mv "$D/c.yml" "$D/x"; sleep 4; mv "$D/x" "$D/c.yml"; sleep 3; code; echo; }
c3() { begin; mv "$D/c.yml" "$D/x"; other; lost; mv "$D/x" "$D/c.yml"; back; }
c4() { begin; chmod 000 "$D/c.yml"; other; lost; chmod 644 "$D/c.yml"; back; }
c5() { begin 6s; sleep 13; cp -p "$D/c.yml" "$D/x"; echo 'default: [' > "$D/c.yml"; other; lost; mv "$D/x" "$D/c.yml"; back; }
c6() { begin; echo 'default: [' > "$D/c.yml"; lost; good > "$D/c.yml"; back; }
c7() { begin; echo 'default: [' > "$D/c.yml"; lost; idle; }
c8() { begin; chmod 000 "$D/c.yml"; other; lost; idle; }
c9() { begin; rm "$D/c.yml"; other; lost; idle; }
c10() { begin; for i in 1 2; do mv "$D/c.yml" "$D/x"; other; lost; mv "$D/x" "$D/c.yml"; back | tr '\n' ' '; sleep 2; done; echo; }
c11() { begin; good > "$D/x"; chmod 000 "$D/x"; mv -f "$D/x" "$D/c.yml"; lost; chmod 644 "$D/c.yml"; back; }
c12() { start 1s; sleep 4; echo -n "$(code), "; good > "$D/x"; touch -d '2020-01-01' "$D/x"; mv "$D/x" "$D/c.yml"; back; }
c13() { begin; : > "$D/c.yml"; lost; good > "$D/c.yml"; back; }
c14() { begin; other; sleep 5; code; echo; }
c15() { begin; mv "$D/c.yml" "$D/x"; other; lost; mv "$D/x" "$D/c.yml"; back | tr '\n' ' '; idle; }
c16() { begin; cp -p "$D/c.yml" "$D/x"; echo 'default: [' > "$D/c.yml"; touch -d '2026-01-01 10:00' "$D/c.yml"; other; lost; mv "$D/x" "$D/c.yml"; back; }
c17() { SOLO=1; c11; }

# review-208
cm() { mkdir "$D/v$1"; [ "$2" = bad ] && echo 'default: [' > "$D/v$1/c.yml" || good | sed "s#/ok#/$2#" > "$D/v$1/c.yml"; ln -s "v$1" "$D/tmp"; mv -T "$D/tmp" "$D/data"; }
body() { curl -s -m 2 "http://127.0.0.1:$P/svc"; }
n1() { cm 1 one; ln -s data/c.yml "$D/c.yml"; start 1s; until_code 200 20; body; cm 2 two; sleep 5; body; echo " $(reloads) reloads"; }
n2() { cm 1 one; ln -s data/c.yml "$D/c.yml"; start 1s; until_code 200 20; sleep 1; mv "$D/data" "$D/gone"; other; lost; mv "$D/gone" "$D/data"; back; }
n3() { begin; mv "$D/c.yml" "$D/x"; mkdir "$D/c.yml"; other; lost; rmdir "$D/c.yml"; mv "$D/x" "$D/c.yml"; back; }
n4() { begin; rm "$D/c.yml"; mkdir "$D/c.yml"; other; lost; idle; }
n5() { begin; good | sed 's#/ok#/older#' > "$D/x"; touch -d '2019-01-01' "$D/x"; mv "$D/x" "$D/c.yml"; sleep 5; body; echo; }
n6() { start 1s; sleep 3; other; sleep 3; a=$(reloads); idle | tr '\n' ' '; good > "$D/c.yml"; back | tr '\n' ' '; sleep 5; echo "$(( $(reloads) - a )) reload for the file"; }
n7() { begin; mv "$D/c.yml" "$D/x"; other; lost; echo 'default: [' > "$D/c.yml"; idle | tr '\n' ' '; good > "$D/c.yml"; back; }
n8() { begin; mv "$D/c.yml" "$D/x"; other; lost; a=$(reloads); good > "$D/c.yml"; back | tr '\n' ' '; sleep 6; echo "$(( $(reloads) - a )) reload"; }
n9() { begin 100ms; mv "$D/c.yml" "$D/x"; other; lost; a=$(reloads); mv "$D/x" "$D/c.yml"; back | tr '\n' ' '; sleep 6; echo "$(( $(reloads) - a )) reload"; }
n10() { begin 5s; mv "$D/c.yml" "$D/x"; other; lost; a=$(reloads); mv "$D/x" "$D/c.yml"; back | tr '\n' ' '; sleep 12; echo "$(( $(reloads) - a )) reload"; }
n11() { begin; for i in 1 2 3 4 5 6; do mv "$D/c.yml" "$D/x"; other; sleep .7; mv "$D/x" "$D/c.yml"; sleep .6; done; sleep 6; code; echo; }
n13() { begin; mv "$D/c.yml" "$D/y"; other; lost; a=$(reloads); good > "$D/x"; chmod 000 "$D/x"; mv "$D/x" "$D/c.yml"; sleep 8; echo -n "$(( $(reloads) - a )) reload, "; chmod 644 "$D/c.yml"; back; }
n12() { begin; chmod 000 "$D/c.yml"; other; lost; p=$(cat "$W/$P.b.pid"); kill -TERM "$p"; for i in $(seq 50); do kill -0 "$p" 2>/dev/null || { echo "stopped"; return; }; sleep .1; done; echo "still running after 5s"; }

names=(
"n13|new config arrives unreadable during an outage: reloads" "n1|config map: symlink swapped to a new config" "n2|config map: symlink gone during a reload, then back" "n3|a directory in its place during a reload, then the file back" "n4|a directory in its place, stays" "n5|new config with an older time" "n6|no file at start, other provider reloads, file arrives" "n7|missing, back invalid and stays, then fixed" "n8|missing, back with a new time: reloads" "n9|check every 100ms: missing, back" "n10|check every 5s: missing, back" "n11|six short outages in a row" "n12|SIGTERM while unreadable"
"c1|edited in place, new time" "c2|moved away and back, no reload meanwhile" "c3|moved away, other provider reloads, moved back"
"c4|chmod 000, other provider reloads, chmod 644" "c5|invalid config, other provider reloads, old file back before the check"
"c6|invalid config, then fixed" "c7|invalid config stays" "c8|unreadable stays" "c9|deleted, stays"
"c10|two outages in a row" "c11|new config arrives unreadable, then chmod 644" "c12|no file at start, arrives with an old time"
"c13|empty file, then fixed" "c14|other provider reloads, file fine" "c15|after the retry" "c16|invalid config with the same time as the good one" "c17|file provider alone: new config unreadable, then chmod 644")
i=0; jobs=()
for n in "${names[@]}"; do i=$((i+1)); ( P=$((21000+i*10)); D="$W/d$i"; mkdir "$D"; ${n%%|*} > "$W/r$i" 2>/dev/null ) & jobs+=($!); done
wait "${jobs[@]}"
i=0; for n in "${names[@]}"; do i=$((i+1)); printf '%s\t%s\n' "${n#*|}" "$(tr '\n' ' ' < "$W/r$i")"; done
cat > app/discovery/provider/zz_race_test.go <<'G'
package provider

import (
	"context"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestZZRace(t *testing.T) {
	name := filepath.Join(t.TempDir(), "c.yml")
	good := []byte("default:\n  - {route: /svc, dest: http://127.0.0.1:8080}\n")
	_ = os.WriteFile(name, good, 0o600)
	f := File{FileName: name, CheckInterval: time.Millisecond, Delay: 2 * time.Millisecond}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	ch := f.Events(ctx)
	var wg sync.WaitGroup
	for range 3 {
		wg.Go(func() {
			for ctx.Err() == nil {
				_, _ = f.List()
			}
		})
	}
	wg.Go(func() {
		for i := 0; ctx.Err() == nil; i++ {
			switch i % 3 {
			case 0:
				_ = os.Rename(name, name+".x")
				_ = os.Rename(name+".x", name)
			case 1:
				_ = os.WriteFile(name, []byte("invalid"), 0o600)
			case 2:
				_ = os.WriteFile(name, good, 0o600)
			}
			time.Sleep(3 * time.Millisecond)
		}
	})
	n := 0
	for range ch {
		n++
	}
	wg.Wait()
	if n == 0 {
		t.Fatal("no events")
	}
}
G
r=$( (cd app && go test -race -count=5 -run 'TestZZRace|TestFile_' ./discovery/provider) 2>&1 ); rc=$?
printf 'race detector: List and Events at once, five times\t%s\n' "$([ $rc = 0 ] && echo pass || echo "FAIL $(grep -c 'DATA RACE' <<<"$r") races")"
rm app/discovery/provider/zz_race_test.go
