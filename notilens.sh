#!/usr/bin/env sh
# NotiLens CLI — zero-dependency shell script
# Usage: source notilens.sh or ./notilens.sh <command> [args]
# Requires: curl, python3 (for state management and JSON building)

VERSION="0.4.0"
WEBHOOK_URL="https://hook.notilens.com/webhook/%s/send"
CONFIG_FILE="$HOME/.notilens_config.json"

# ── Helpers ───────────────────────────────────────────────────────────────────

_nl_now_ms() {
    if command -v python3 >/dev/null 2>&1; then
        python3 -c "import time; print(int(time.time()*1000))"
    elif command -v perl >/dev/null 2>&1; then
        perl -e "print int(time()*1000)"
    else
        echo $(($(date +%s) * 1000))
    fi
}

_nl_escape_json() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/$/\\n/g' | tr -d '\n' | sed 's/\\n$//'
}

_nl_os_user() {
    u="${USER:-${USERNAME:-}}"
    [ -z "$u" ] && u="unknown"
    printf '%s' "$u"
}

_nl_get_agent() {
    agent="$1"
    [ ! -f "$CONFIG_FILE" ] && return 1
    block=$(grep -o "\"${agent}\"[[:space:]]*:[[:space:]]*{[^}]*}" "$CONFIG_FILE" 2>/dev/null)
    [ -z "$block" ] && return 1
    _NL_TOKEN=$(printf '%s' "$block" | grep -o '"token"[[:space:]]*:[[:space:]]*"[^"]*"' | sed 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/')
    _NL_SECRET=$(printf '%s' "$block" | grep -o '"secret"[[:space:]]*:[[:space:]]*"[^"]*"' | sed 's/.*"secret"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/')
    [ -z "$_NL_TOKEN" ] || [ -z "$_NL_SECRET" ] && return 1
    return 0
}

_nl_save_agent() {
    agent="$1"; token="$2"; secret="$3"
    if [ ! -f "$CONFIG_FILE" ]; then
        printf '{}' > "$CONFIG_FILE"
        chmod 600 "$CONFIG_FILE"
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$CONFIG_FILE" "$agent" "$token" "$secret" <<'EOF'
import json, sys
path, agent, token, secret = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
try:
    with open(path) as f: cfg = json.load(f)
except: cfg = {}
cfg[agent] = {"token": token, "secret": secret}
with open(path, "w") as f: json.dump(cfg, f, indent=2)
EOF
    else
        if grep -q "\"${agent}\"" "$CONFIG_FILE" 2>/dev/null; then
            sed -i.bak "s|\"${agent}\"[[:space:]]*:[[:space:]]*{[^}]*}|\"${agent}\":{\"token\":\"${token}\",\"secret\":\"${secret}\"}|g" "$CONFIG_FILE"
        else
            sed -i.bak "s|}$|,\"${agent}\":{\"token\":\"${token}\",\"secret\":\"${secret}\"}}|" "$CONFIG_FILE"
        fi
        rm -f "${CONFIG_FILE}.bak"
    fi
}

_nl_remove_agent() {
    agent="$1"
    [ ! -f "$CONFIG_FILE" ] && return 1
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$CONFIG_FILE" "$agent" <<'EOF'
import json, sys
path, agent = sys.argv[1], sys.argv[2]
try:
    with open(path) as f: cfg = json.load(f)
except: cfg = {}
if agent not in cfg: sys.exit(1)
del cfg[agent]
with open(path, "w") as f: json.dump(cfg, f, indent=2)
EOF
    fi
}

_nl_list_agents() {
    [ ! -f "$CONFIG_FILE" ] && return
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$CONFIG_FILE" <<'EOF'
import json, sys
try:
    with open(sys.argv[1]) as f: cfg = json.load(f)
    for a in cfg: print(" ", a)
except: pass
EOF
    else
        grep -o '"[^"]*"[[:space:]]*:[[:space:]]*{' "$CONFIG_FILE" | sed 's/"//g; s/[[:space:]]*:[[:space:]]*{//'
    fi
}

# ── State & pointer files ──────────────────────────────────────────────────────

_nl_state_file() {
    # Keyed by run_id, not label
    agent="$1"; run_id="$2"
    user=$(_nl_os_user)
    a=$(printf '%s' "$agent"  | tr '/' '_')
    r=$(printf '%s' "$run_id" | tr '/' '_')
    printf '%s' "${TMPDIR:-/tmp}/notilens_${user}_${a}_${r}.json"
}

_nl_pointer_file() {
    agent="$1"; label="$2"
    user=$(_nl_os_user)
    a=$(printf '%s' "$agent" | tr '/' '_')
    l=$(printf '%s' "$label" | tr '/' '_')
    printf '%s' "${TMPDIR:-/tmp}/notilens_${user}_${a}_${l}.ptr"
}

_nl_read_pointer() {
    # Returns run_id stored in pointer file, or empty string
    pf=$(_nl_pointer_file "$1" "$2")
    [ -f "$pf" ] && cat "$pf" || printf ''
}

_nl_write_pointer() {
    pf=$(_nl_pointer_file "$1" "$2")
    printf '%s' "$3" > "$pf"
}

_nl_delete_pointer() {
    pf=$(_nl_pointer_file "$1" "$2")
    rm -f "$pf"
}

_nl_gen_run_id() {
    ms=$(_nl_now_ms)
    if command -v python3 >/dev/null 2>&1; then
        hex=$(python3 -c "import random; print(format(random.randint(0, 0xffffffff), '08x'))")
    else
        hex=$(printf '%08x' $((RANDOM * RANDOM & 0xffffffff)))
    fi
    printf 'run_%s_%s' "$ms" "$hex"
}

_nl_cleanup_stale() {
    agent="$1"
    user=$(_nl_os_user)
    prefix="notilens_${user}_${agent}_"
    tmpdir="${TMPDIR:-/tmp}"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$tmpdir" "$prefix" <<'EOF'
import os, sys, time
tmpdir, prefix = sys.argv[1], sys.argv[2]
cutoff = time.time() - 86400
try:
    for name in os.listdir(tmpdir):
        if not name.startswith(prefix): continue
        if not (name.endswith(".json") or name.endswith(".ptr")): continue
        path = os.path.join(tmpdir, name)
        try:
            if os.path.getmtime(path) < cutoff:
                os.remove(path)
        except: pass
except: pass
EOF
    fi
}

_nl_resolve_run_id() {
    # Sets _RUN_ID from pointer file; exits with error if not found
    agent="$1"; label="$2"
    _RUN_ID=$(_nl_read_pointer "$agent" "$label")
    if [ -z "$_RUN_ID" ]; then
        printf 'Error: No active run for task "%s" on agent "%s". Run task.start first.\n' "$label" "$agent" >&2
        return 1
    fi
}

_nl_read_state() {
    sf="$1"
    [ -f "$sf" ] && cat "$sf" || printf '{}'
}

_nl_write_state() {
    sf="$1"; shift
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$sf" "$@" <<'EOF'
import json, sys
path = sys.argv[1]
args = sys.argv[2:]
d = {}
for i in range(0, len(args), 2):
    k, v = args[i], args[i+1]
    try: v = int(v)
    except ValueError:
        try: v = float(v)
        except ValueError: pass
    d[k] = v
with open(path, "w") as f: json.dump(d, f, indent=2)
EOF
    fi
}

_nl_update_state() {
    sf="$1"; shift
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$sf" "$@" <<'EOF'
import json, sys
path = sys.argv[1]
args = sys.argv[2:]
try:
    with open(path) as f: d = json.load(f)
except: d = {}
for i in range(0, len(args), 2):
    k, v = args[i], args[i+1]
    if v == "null":
        d[k] = None
    else:
        try: v = int(v)
        except ValueError:
            try: v = float(v)
            except ValueError: pass
        d[k] = v
with open(path, "w") as f: json.dump(d, f, indent=2)
EOF
    fi
}

_nl_delete_state() {
    rm -f "$1"
}

_nl_get_state_val() {
    sf="$1"; key="$2"
    [ ! -f "$sf" ] && printf '0' && return
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$sf" "$key" <<'EOF'
import json, sys
try:
    with open(sys.argv[1]) as f: d = json.load(f)
    print(d.get(sys.argv[2], 0) or 0)
except: print(0)
EOF
    else
        printf '0'
    fi
}

# ── Event type ─────────────────────────────────────────────────────────────────

_nl_event_type() {
    case "$1" in
        task.completed|output.generated|input.approved) printf 'success' ;;
        task.failed|task.timeout|task.error|task.terminated|output.failed) printf 'urgent' ;;
        task.retry|task.cancelled|input.required|input.rejected) printf 'warning' ;;
        *) printf 'info' ;;
    esac
}

_nl_actionable_default() {
    case "$1" in
        task.error|task.failed|task.timeout|task.retry|task.loop|\
        output.failed|input.required|input.rejected) printf 'true' ;;
        *) printf 'false' ;;
    esac
}

# ── Core send ──────────────────────────────────────────────────────────────────

_nl_send() {
    # Args: event message agent label run_id token secret [ev_type] [is_actionable]
    #       [image_url] [open_url] [download_url] [tags]
    event="$1"; message="$2"; agent="$3"; label="$4"; run_id="$5"
    token="$6"; secret="$7"; ev_type="$8"; is_actionable="$9"
    image_url="${10}"; open_url="${11}"; download_url="${12}"; tags="${13}"

    [ -z "$ev_type" ]       && ev_type=$(_nl_event_type "$event")
    [ -z "$is_actionable" ] && is_actionable=$(_nl_actionable_default "$event")

    ts=$(python3 -c "import time; print(round(time.time(),3))" 2>/dev/null || echo "0")

    if [ -n "$label" ]; then
        title="${agent} | ${label} | ${event}"
    else
        title="${agent} | ${event}"
    fi

    # Build meta
    meta_json="{\"agent\":\"${agent}\""
    [ -n "$run_id" ] && meta_json="${meta_json},\"run_id\":\"${run_id}\""
    [ -n "$label"  ] && meta_json="${meta_json},\"task\":\"$(_nl_escape_json "$label")\""

    if command -v python3 >/dev/null 2>&1 && [ -n "$run_id" ]; then
        sf=$(_nl_state_file "$agent" "$run_id")
        if [ -f "$sf" ]; then
            extra=$(python3 - "$sf" <<'EOF'
import json, time, sys
try:
    with open(sys.argv[1]) as f: d = json.load(f)
except: d = {}
now         = int(time.time() * 1000)
start_time  = d.get("start_time", 0) or 0
queued_at   = d.get("queued_at", 0) or 0
pause_total = d.get("pause_total_ms", 0) or 0
wait_total  = d.get("wait_total_ms", 0) or 0
paused_at   = d.get("paused_at", 0) or 0
wait_at     = d.get("wait_at", 0) or 0
if paused_at > 0: pause_total += now - paused_at
if wait_at   > 0: wait_total  += now - wait_at
total_ms  = now - start_time if start_time > 0 else 0
queue_ms  = start_time - queued_at if (start_time > 0 and queued_at > 0) else 0
active_ms = max(0, total_ms - pause_total - wait_total)
parts = []
if total_ms  > 0: parts.append(f'"total_duration_ms":{total_ms}')
if queue_ms  > 0: parts.append(f'"queue_ms":{queue_ms}')
if pause_total > 0: parts.append(f'"pause_ms":{pause_total}')
if wait_total  > 0: parts.append(f'"wait_ms":{wait_total}')
if active_ms > 0: parts.append(f'"active_ms":{active_ms}')
rc = d.get("retry_count", 0) or 0
lc = d.get("loop_count", 0) or 0
ec = d.get("error_count", 0) or 0
pc = d.get("pause_count", 0) or 0
wc = d.get("wait_count", 0) or 0
if rc > 0: parts.append(f'"retry_count":{rc}')
if lc > 0: parts.append(f'"loop_count":{lc}')
if ec > 0: parts.append(f'"error_count":{ec}')
if pc > 0: parts.append(f'"pause_count":{pc}')
if wc > 0: parts.append(f'"wait_count":{wc}')
m = d.get("metrics", {}) or {}
for k, v in m.items():
    parts.append(f'"{k}":{json.dumps(v)}')
if parts:
    print("," + ",".join(parts))
EOF
)
            meta_json="${meta_json}${extra}"
        fi
    fi
    meta_json="${meta_json}}"

    url=$(printf "$WEBHOOK_URL" "$token")

    payload=$(printf '{"event":"%s","title":"%s","message":"%s","type":"%s","agent":"%s","task_id":"%s","is_actionable":%s,"image_url":"%s","open_url":"%s","download_url":"%s","tags":"%s","ts":%s,"meta":%s}' \
        "$(_nl_escape_json "$event")" \
        "$(_nl_escape_json "$title")" \
        "$(_nl_escape_json "$message")" \
        "$ev_type" \
        "$(_nl_escape_json "$agent")" \
        "$(_nl_escape_json "$label")" \
        "$is_actionable" \
        "$(_nl_escape_json "$image_url")" \
        "$(_nl_escape_json "$open_url")" \
        "$(_nl_escape_json "$download_url")" \
        "$(_nl_escape_json "$tags")" \
        "$ts" \
        "$meta_json")

    # Fire-and-forget — background curl, never blocks the caller
    curl -sf -X POST "$url" \
        -H "Content-Type: application/json" \
        -H "X-NOTILENS-KEY: $secret" \
        -H "User-Agent: NotiLens-SDK/$VERSION" \
        -d "$payload" \
        --max-time 10 \
        -o /dev/null 2>/dev/null &
}

_nl_resolve_creds() {
    # Sets _NL_TOKEN and _NL_SECRET; returns 1 on failure
    agent="$1"
    _NL_TOKEN="${NOTILENS_TOKEN:-}"
    _NL_SECRET="${NOTILENS_SECRET:-}"
    if [ -z "$_NL_TOKEN" ] || [ -z "$_NL_SECRET" ]; then
        if ! _nl_get_agent "$agent"; then
            printf 'Error: Agent "%s" not configured. Run: notilens init --agent %s --token TOKEN --secret SECRET\n' "$agent" "$agent" >&2
            return 1
        fi
        [ -z "$_NL_TOKEN"  ] && _NL_TOKEN="$_NL_TOKEN"
        [ -z "$_NL_SECRET" ] && _NL_SECRET="$_NL_SECRET"
    fi
}

_nl_parse_flags() {
    # Parses common flags from args. Sets: _AGENT _LABEL _TYPE _IMAGE_URL _OPEN_URL _DOWNLOAD_URL _TAGS _IS_ACTIONABLE
    _AGENT=""; _LABEL=""; _TYPE=""; _IMAGE_URL=""; _OPEN_URL=""; _DOWNLOAD_URL=""; _TAGS=""; _IS_ACTIONABLE=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --agent)         _AGENT="$2";          shift 2 ;;
            --task)          _LABEL="$2";          shift 2 ;;
            --type)          _TYPE="$2";           shift 2 ;;
            --image_url)     _IMAGE_URL="$2";      shift 2 ;;
            --open_url)      _OPEN_URL="$2";       shift 2 ;;
            --download_url)  _DOWNLOAD_URL="$2";   shift 2 ;;
            --tags)          _TAGS="$2";           shift 2 ;;
            --is_actionable) _IS_ACTIONABLE="$2";  shift 2 ;;
            *) shift ;;
        esac
    done
    if [ -z "$_AGENT" ]; then
        printf 'Error: --agent is required\n' >&2; return 1
    fi
}

# ── Commands ───────────────────────────────────────────────────────────────────

notilens() {
    command="$1"; shift

    case "$command" in

    init)
        agent=""; token=""; secret=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --agent)  agent="$2";  shift 2 ;;
                --token)  token="$2";  shift 2 ;;
                --secret) secret="$2"; shift 2 ;;
                *) shift ;;
            esac
        done
        if [ -z "$agent" ] || [ -z "$token" ] || [ -z "$secret" ]; then
            printf 'Usage: notilens init --agent <name> --token <token> --secret <secret>\n' >&2
            return 1
        fi
        _nl_save_agent "$agent" "$token" "$secret"
        printf 'Agent "%s" saved\n' "$agent"
        ;;

    agents)
        agents=$(_nl_list_agents)
        [ -z "$agents" ] && printf 'No agents configured.\n' || printf '%s\n' "$agents"
        ;;

    remove-agent)
        [ -z "$1" ] && printf 'Usage: notilens remove-agent <agent>\n' >&2 && return 1
        _nl_remove_agent "$1" && printf 'Agent "%s" removed\n' "$1" || printf 'Agent "%s" not found\n' "$1" >&2
        ;;

    task.queue)
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_cleanup_stale "$_AGENT"
        run_id=$(_nl_gen_run_id)
        sf=$(_nl_state_file "$_AGENT" "$run_id")
        _nl_write_state "$sf" \
            agent "$_AGENT" task "$_LABEL" run_id "$run_id" \
            queued_at "$(_nl_now_ms)" \
            retry_count 0 loop_count 0 error_count 0 \
            pause_count 0 wait_count 0 \
            pause_total_ms 0 wait_total_ms 0
        _nl_write_pointer "$_AGENT" "$_LABEL" "$run_id"
        _nl_send "task.queued" "Task queued" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        printf '%s\n' "$run_id"
        ;;

    task.start)
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_cleanup_stale "$_AGENT"
        # Reuse existing run_id if already queued, else generate new
        run_id=$(_nl_read_pointer "$_AGENT" "$_LABEL")
        if [ -n "$run_id" ]; then
            sf=$(_nl_state_file "$_AGENT" "$run_id")
            _nl_update_state "$sf" start_time "$(_nl_now_ms)"
        else
            run_id=$(_nl_gen_run_id)
            sf=$(_nl_state_file "$_AGENT" "$run_id")
            _nl_write_state "$sf" \
                agent "$_AGENT" task "$_LABEL" run_id "$run_id" \
                start_time "$(_nl_now_ms)" \
                retry_count 0 loop_count 0 error_count 0 \
                pause_count 0 wait_count 0 \
                pause_total_ms 0 wait_total_ms 0
            _nl_write_pointer "$_AGENT" "$_LABEL" "$run_id"
        fi
        _nl_send "task.started" "Task started" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        printf '%s\n' "$run_id"
        ;;

    task.progress)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        _nl_send "task.progress" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.loop)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        count=$(( $(_nl_get_state_val "$sf" loop_count) + 1 ))
        _nl_update_state "$sf" loop_count "$count"
        _nl_send "task.loop" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.retry)
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        count=$(( $(_nl_get_state_val "$sf" retry_count) + 1 ))
        _nl_update_state "$sf" retry_count "$count"
        _nl_send "task.retry" "Retrying task" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.stop)
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        _nl_send "task.stopped" "Task stopped" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.pause)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        count=$(( $(_nl_get_state_val "$sf" pause_count) + 1 ))
        _nl_update_state "$sf" paused_at "$(_nl_now_ms)" pause_count "$count"
        _nl_send "task.paused" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.resume)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        if command -v python3 >/dev/null 2>&1 && [ -f "$sf" ]; then
            python3 - "$sf" <<'EOF'
import json, time, sys
path = sys.argv[1]
try:
    with open(path) as f: d = json.load(f)
except: d = {}
now = int(time.time() * 1000)
paused_at = d.get("paused_at", 0) or 0
wait_at   = d.get("wait_at", 0) or 0
if paused_at > 0:
    d["pause_total_ms"] = (d.get("pause_total_ms", 0) or 0) + (now - paused_at)
    d["paused_at"] = None
if wait_at > 0:
    d["wait_total_ms"] = (d.get("wait_total_ms", 0) or 0) + (now - wait_at)
    d["wait_at"] = None
with open(path, "w") as f: json.dump(d, f, indent=2)
EOF
        fi
        _nl_send "task.resumed" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.wait)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        count=$(( $(_nl_get_state_val "$sf" wait_count) + 1 ))
        _nl_update_state "$sf" wait_at "$(_nl_now_ms)" wait_count "$count"
        _nl_send "task.waiting" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.error)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        count=$(( $(_nl_get_state_val "$sf" error_count) + 1 ))
        _nl_update_state "$sf" last_error "$msg" error_count "$count"
        _nl_send "task.error" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    task.fail)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        _nl_send "task.failed" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        _nl_delete_state "$(_nl_state_file "$_AGENT" "$_RUN_ID")"
        _nl_delete_pointer "$_AGENT" "$_LABEL"
        ;;

    task.timeout)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        _nl_send "task.timeout" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        _nl_delete_state "$(_nl_state_file "$_AGENT" "$_RUN_ID")"
        _nl_delete_pointer "$_AGENT" "$_LABEL"
        ;;

    task.cancel)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        _nl_send "task.cancelled" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        _nl_delete_state "$(_nl_state_file "$_AGENT" "$_RUN_ID")"
        _nl_delete_pointer "$_AGENT" "$_LABEL"
        ;;

    task.terminate)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        _nl_send "task.terminated" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        _nl_delete_state "$(_nl_state_file "$_AGENT" "$_RUN_ID")"
        _nl_delete_pointer "$_AGENT" "$_LABEL"
        ;;

    task.complete)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_creds "$_AGENT" || return 1
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        _nl_send "task.completed" "$msg" "$_AGENT" "$_LABEL" "$_RUN_ID" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        _nl_delete_state "$(_nl_state_file "$_AGENT" "$_RUN_ID")"
        _nl_delete_pointer "$_AGENT" "$_LABEL"
        ;;

    metric)
        # metric key=value [key=value ...] --agent <agent> --task <label>
        metrics=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --*) break ;;
                *=*) metrics="$metrics $1"; shift ;;
                *) shift ;;
            esac
        done
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        if command -v python3 >/dev/null 2>&1; then
            python3 - "$sf" $metrics <<'EOF'
import json, sys
path = sys.argv[1]
pairs = sys.argv[2:]
try:
    with open(path) as f: d = json.load(f)
except: d = {}
m = d.get("metrics", {})
for kv in pairs:
    eq = kv.index("=")
    k, v = kv[:eq], kv[eq+1:]
    try:
        fv = float(v)
        m[k] = m[k] + fv if isinstance(m.get(k), (int, float)) else fv
    except ValueError:
        m[k] = v
d["metrics"] = m
with open(path, "w") as f: json.dump(d, f, indent=2)
print("Metrics:", ", ".join(f"{k}={v}" for k,v in m.items()))
EOF
        fi
        ;;

    metric.reset)
        key=""
        case "$1" in --*) ;; *) key="$1"; shift ;; esac
        _nl_parse_flags "$@" || return 1
        if [ -z "$_LABEL" ]; then printf 'Error: --task is required\n' >&2; return 1; fi
        _nl_resolve_run_id "$_AGENT" "$_LABEL" || return 1
        sf=$(_nl_state_file "$_AGENT" "$_RUN_ID")
        if command -v python3 >/dev/null 2>&1; then
            python3 - "$sf" "$key" <<'EOF'
import json, sys
path, key = sys.argv[1], sys.argv[2]
try:
    with open(path) as f: d = json.load(f)
except: d = {}
if key:
    d.setdefault("metrics", {}).pop(key, None)
    print(f"Metric '{key}' reset")
else:
    d["metrics"] = {}
    print("All metrics reset")
with open(path, "w") as f: json.dump(d, f, indent=2)
EOF
        fi
        ;;

    output.generate)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        _nl_resolve_creds "$_AGENT" || return 1
        run_id=""; [ -n "$_LABEL" ] && run_id=$(_nl_read_pointer "$_AGENT" "$_LABEL")
        _nl_send "output.generated" "$msg" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    output.fail)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        _nl_resolve_creds "$_AGENT" || return 1
        run_id=""; [ -n "$_LABEL" ] && run_id=$(_nl_read_pointer "$_AGENT" "$_LABEL")
        _nl_send "output.failed" "$msg" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    input.required)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        _nl_resolve_creds "$_AGENT" || return 1
        run_id=""; [ -n "$_LABEL" ] && run_id=$(_nl_read_pointer "$_AGENT" "$_LABEL")
        _nl_send "input.required" "$msg" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    input.approve)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        _nl_resolve_creds "$_AGENT" || return 1
        run_id=""; [ -n "$_LABEL" ] && run_id=$(_nl_read_pointer "$_AGENT" "$_LABEL")
        _nl_send "input.approved" "$msg" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    input.reject)
        msg="$1"; shift
        _nl_parse_flags "$@" || return 1
        _nl_resolve_creds "$_AGENT" || return 1
        run_id=""; [ -n "$_LABEL" ] && run_id=$(_nl_read_pointer "$_AGENT" "$_LABEL")
        _nl_send "input.rejected" "$msg" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    track)
        event="$1"; msg="$2"; shift 2
        _nl_parse_flags "$@" || return 1
        _nl_resolve_creds "$_AGENT" || return 1
        run_id=""; [ -n "$_LABEL" ] && run_id=$(_nl_read_pointer "$_AGENT" "$_LABEL")
        _nl_send "$event" "$msg" "$_AGENT" "$_LABEL" "$run_id" \
            "$_NL_TOKEN" "$_NL_SECRET" "$_TYPE" "$_IS_ACTIONABLE" \
            "$_IMAGE_URL" "$_OPEN_URL" "$_DOWNLOAD_URL" "$_TAGS"
        ;;

    version) printf 'NotiLens v%s\n' "$VERSION" ;;

    *)
        cat <<USAGE
Usage:
  notilens init --agent <name> --token <token> --secret <secret>
  notilens agents
  notilens remove-agent <agent>

Task Lifecycle:
  notilens task.queue           --agent <agent> --task <label>
  notilens task.start           --agent <agent> --task <label>
  notilens task.progress  "msg" --agent <agent> --task <label>
  notilens task.loop      "msg" --agent <agent> --task <label>
  notilens task.retry           --agent <agent> --task <label>
  notilens task.stop            --agent <agent> --task <label>
  notilens task.pause     "msg" --agent <agent> --task <label>
  notilens task.resume    "msg" --agent <agent> --task <label>
  notilens task.wait      "msg" --agent <agent> --task <label>
  notilens task.error     "msg" --agent <agent> --task <label>
  notilens task.fail      "msg" --agent <agent> --task <label>
  notilens task.timeout   "msg" --agent <agent> --task <label>
  notilens task.cancel    "msg" --agent <agent> --task <label>
  notilens task.terminate "msg" --agent <agent> --task <label>
  notilens task.complete  "msg" --agent <agent> --task <label>

Output / Input:
  notilens output.generate "msg" --agent <agent> [--task <label>]
  notilens output.fail     "msg" --agent <agent> [--task <label>]
  notilens input.required  "msg" --agent <agent> [--task <label>]
  notilens input.approve   "msg" --agent <agent> [--task <label>]
  notilens input.reject    "msg" --agent <agent> [--task <label>]

Metrics:
  notilens metric       tokens=512 cost=0.003 --agent <agent> --task <label>
  notilens metric.reset tokens               --agent <agent> --task <label>
  notilens metric.reset                      --agent <agent> --task <label>

Generic:
  notilens track <event> "msg" --agent <agent> [--task <label>]

Options:
  --type success|warning|urgent|info
  --image_url <url>      --open_url <url>      --download_url <url>
  --tags "tag1,tag2"     --is_actionable true|false

Notes:
  --task is a semantic label (e.g. email, report). task.start prints the run_id.
  Concurrent runs of the same label never conflict — each gets a unique run_id.

Other:
  notilens version
USAGE
        ;;
    esac
}

# ── Standalone CLI entrypoint ──────────────────────────────────────────────────

# If run directly (not sourced), invoke notilens with all args
if [ "$(basename "$0")" = "notilens.sh" ] || [ "$(basename "$0")" = "notilens" ]; then
    notilens "$@"
fi
