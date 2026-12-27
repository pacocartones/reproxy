#!/usr/bin/env bash
# real binary, file provider plus a fake consul catalog that asks for reloads; cases run in parallel
set -u
W=$(mktemp -d); trap 'kill $(cat "$W"/*.pid 2>/dev/null) 2>/dev/null' EXIT
(cd app && go build -o "$W/reproxy" .) || exit 1
git fetch -q --depth 1 origin 5528c8d3ff79af9652f01d5061e6cdb70ad4146f && git worktree add -q -f "$W/old" FETCH_HEAD \
  && (cd "$W/old/app" && go build -o "$W/reproxy-old" .)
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
    --consul-catalog.enabled --consul-catalog.address=http://127.0.0.1:$((P+1)) > "$D/log" 2>&1 & echo $! > "$W/$P.b.pid"; }
lost() { until_code 502 15 && echo -n "routes lost, " || echo -n "routes kept, "; }
back() { until_code 200 15 && echo "then back" || echo "still out 15s after the file is back"; }
idle() { sleep 8; a=$(reloads); sleep 12; echo "$(( $(reloads) - a )) reloads in 12s"; }
begin() { good > "$D/c.yml"; touch -d '2026-01-01 10:00' "$D/c.yml"; start "${1:-1s}"; until_code 200 20 || echo -n "NOT READY "; sleep 1.5; }

c1() { begin; good | sed 's#/ok#/new#' > "$D/c.yml"; sleep 5; curl -s "http://127.0.0.1:$P/svc"; echo; }
c2() { begin; mv "$D/c.yml" "$D/x"; sleep 4; mv "$D/x" "$D/c.yml"; sleep 3; code; echo; }
c3() { begin; mv "$D/c.yml" "$D/x"; other; lost; mv "$D/x" "$D/c.yml"; back; }
c4() { begin; chmod 000 "$D/c.yml"; other; lost; chmod 644 "$D/c.yml"; back; }
c5() { begin 6s; cp -p "$D/c.yml" "$D/x"; echo 'default: [' > "$D/c.yml"; other; lost; mv "$D/x" "$D/c.yml"; back; }
c6() { begin; echo 'default: [' > "$D/c.yml"; lost; good > "$D/c.yml"; back; }
c7() { begin; echo 'default: [' > "$D/c.yml"; lost; idle; }
c8() { begin; chmod 000 "$D/c.yml"; other; lost; idle; }
c9() { begin; rm "$D/c.yml"; other; lost; idle; }
c10() { begin; for i in 1 2; do mv "$D/c.yml" "$D/x"; other; lost; mv "$D/x" "$D/c.yml"; back | tr '\n' ' '; sleep 2; done; echo; }
c11() { begin; good > "$D/x"; chmod 000 "$D/x"; mv -f "$D/x" "$D/c.yml"; lost; chmod 644 "$D/c.yml"; back; }
c12() { start 1s; sleep 4; code | tr '\n' ' '; good > "$D/x"; touch -d '2020-01-01' "$D/x"; mv "$D/x" "$D/c.yml"; back; }
c13() { begin; : > "$D/c.yml"; lost; good > "$D/c.yml"; back; }
c14() { begin; other; sleep 5; code; echo; }
c15() { begin; mv "$D/c.yml" "$D/x"; other; lost; mv "$D/x" "$D/c.yml"; back | tr '\n' ' '; idle; }
stat() { # binary, source
  echo 1 > "$D/n"; python3 "$W/srv.py" $((P+1)) "$D/n" & echo $! > "$W/$P.a.pid"
  "$1" --listen=127.0.0.1:$P --static.enabled --static.rule="*,$2,http://127.0.0.1:$((P+1))/\$1" > "$D/log" 2>&1 & echo $! > "$W/$P.b.pid"
  first=000; while [ $first = 000 ] && kill -0 $!; do first=$(code); done; sleep 4; echo "at once $first, after 4s $(code)"; }
s1() { stat "$W/reproxy" '^/(.*)'; }
s2() { stat "$W/reproxy" '/(.*)'; }
s3() { stat "$W/reproxy-old" '^/(.*)'; }
s4() { stat "$W/reproxy-old" '/(.*)'; }

names=(
"c1|edited in place, new time" "c2|moved away and back, no reload meanwhile" "c3|moved away, other provider reloads, moved back"
"c4|chmod 000, other provider reloads, chmod 644" "c5|invalid config, other provider reloads, old file back before the check"
"c6|invalid config, then fixed" "c7|invalid config stays" "c8|unreadable stays" "c9|deleted, stays"
"c10|two outages in a row" "c11|new config arrives unreadable, then chmod 644" "c12|no file at start, arrives with an old time"
"c13|empty file, then fixed" "c14|other provider reloads, file fine" "c15|after the retry"
"s1|static *,^/(.*)" "s2|static *,/(.*)" "s3|static *,^/(.*) at 5528c8d" "s4|static *,/(.*) at 5528c8d")
i=0; jobs=()
for n in "${names[@]}"; do i=$((i+1)); ( P=$((21000+i*10)); D="$W/d$i"; mkdir "$D"; ${n%%|*} > "$W/r$i" 2>/dev/null ) & jobs+=($!); done
wait "${jobs[@]}"
i=0; for n in "${names[@]}"; do i=$((i+1)); printf '%s\t%s\n' "${n#*|}" "$(tr '\n' ' ' < "$W/r$i")"; done
