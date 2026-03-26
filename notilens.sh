#!/usr/bin/env sh
# NotiLens CLI — zero-dependency shell script
# Usage: source notilens.sh or ./notilens.sh <command> [args]
# Requires: curl, and either jq (optional) or awk for JSON building

VERSION="0.3.0"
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

_nl_build_json() {
    # Usage: _nl_build_json key value key value ...
    json="{"
    first=1
    while [ $# -ge 2 ]; do
        key="$1"
        val="$2"
        shift 2
        comma=""
        [ $first -eq 0 ] && comma=","
        first=0
        # Detect boolean / number / null
        case "$val" in
            true|false|null) json="${json}${comma}\"${key}\":${val}" ;;
            *[!0-9.]*|'')   json="${json}${comma}\"${key}\":\"$(_nl_escape_json "$val")\"" ;;
            *)               json="${json}${comma}\"${key}\":${val}" ;;
        esac
    done
    json="${json}}"
    printf '%s' "$json"
}

_nl_get_agent() {
    agent="$1"
    [ ! -f "$CONFIG_FILE" ] && return 1
    # Extract token and secret using grep/sed (no jq needed)
    # Config format: {"agent":{"token":"...","secret":"..."}}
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
    # Use python3/python to safely write JSON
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
        # Fallback: append/replace with sed
        if grep -q "\"${agent}\"" "$CONFIG_FILE" 2>/dev/null; then
            # Replace existing — simplistic, works for single-line values
            sed -i.bak "s|\"${agent}\"[[:space:]]*:[[:space:]]*{[^}]*}|\"${agent}\":{\"token\":\"${token}\",\"secret\":\"${secret}\"}|g" "$CONFIG_FILE"
        else
            # Insert before closing }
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

# ── State file ────────────────────────────────────────────────────────────────

_nl_state_file() {
    agent="$1"; task_id="$2"
    user="${USER:-${USERNAME:-unknown}}"
    a=$(printf '%s' "$agent"  | tr '/' '_')
    t=$(printf '%s' "$task_id" | tr '/' '_')
    printf '%s' "${TMPDIR:-/tmp}/notilens_${user}_${a}_${t}.json"
}

_nl_read_state() {
    sf="$1"
    [ -f "$sf" ] && cat "$sf" || printf '{}'
}

_nl_write_state() {
    sf="$1"; shift
    # Args: key value key value ...
    if command -v python3 >/dev/null 2>&1; then
        args="$*"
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

_nl_calc_duration() {
    sf="$1"
    [ ! -f "$sf" ] && printf '0' && return
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$sf" <<'EOF'
import json, time, sys
try:
    with open(sys.argv[1]) as f: d = json.load(f)
    start = d.get("start_time", 0)
    print(int(time.time()*1000) - start if start else 0)
except: print(0)
EOF
    else
        printf '0'
    fi
}

_nl_get_state_val() {
    sf="$1"; key="$2"
    [ ! -f "$sf" ] && printf '0' && return
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$sf" "$key" <<'EOF'
import json, sys
try:
    with open(sys.argv[1]) as f: d = json.load(f)
    print(d.get(sys.argv[2], 0))
except: print(0)
EOF
    else
        printf '0'
    fi
}

# ── Event type ────────────────────────────────────────────────────────────────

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

# ── Core send ─────────────────────────────────────────────────────────────────

_nl_send() {
    event="$1"; message="$2"; agent="$3"; task_id="$4"
    token="$5"; secret="$6"
    ev_type="$7"; is_actionable="$8"
    image_url="$9"; open_url="${10}"; download_url="${11}"; tags="${12}"

    sf=$(_nl_state_file "$agent" "$task_id")
    duration=$(_nl_get_state_val "$sf" "duration_ms")
    retry_count=$(_nl_get_state_val "$sf" "retry_count")
    loop_count=$(_nl_get_state_val "$sf" "loop_count")

    title="${agent} | ${task_id} | ${event}"
    [ -z "$task_id" ] && title="${agent} | ${event}"

    [ -z "$ev_type" ]        && ev_type=$(_nl_event_type "$event")
    [ -z "$is_actionable" ]  && is_actionable=$(_nl_actionable_default "$event")

    ts=$(python3 -c "import time; print(round(time.time(),3))" 2>/dev/null || echo "0")

    # Build meta
    meta_json="{\"agent\":\"${agent}\""
    [ "$duration"    -gt 0 ] 2>/dev/null && meta_json="${meta_json},\"duration_ms\":${duration}"
    [ "$retry_count" -gt 0 ] 2>/dev/null && meta_json="${meta_json},\"retry_count\":${retry_count}"
    [ "$loop_count"  -gt 0 ] 2>/dev/null && meta_json="${meta_json},\"loop_count\":${loop_count}"

    # Merge extra meta from state metrics
    if command -v python3 >/dev/null 2>&1 && [ -f "$sf" ]; then
        extra=$(python3 - "$sf" <<'EOF'
import json, sys
try:
    with open(sys.argv[1]) as f: d = json.load(f)
    m = d.get("metrics", {})
    if m:
        print("," + ",".join(f'"{k}":{json.dumps(v)}' for k,v in m.items()))
except: pass
EOF
)
        meta_json="${meta_json}${extra}"
    fi
    meta_json="${meta_json}}"

    url=$(printf "$WEBHOOK_URL" "$token")

    payload=$(printf '{"event":"%s","title":"%s","message":"%s","type":"%s","agent":"%s","task_id":"%s","is_actionable":%s,"image_url":"%s","open_url":"%s","download_url":"%s","tags":"%s","ts":%s,"meta":%s}' \
        "$(_nl_escape_json "$event")" \
        "$(_nl_escape_json "$title")" \
        "$(_nl_escape_json "$message")" \
        "$ev_type" \
        "$(_nl_escape_json "$agent")" \
        "$(_nl_escape_json "$task_id")" \
        "$is_actionable" \
        "$(_nl_escape_json "$image_url")" \
        "$(_nl_escape_json "$open_url")" \
        "$(_nl_escape_json "$download_url")" \
        "$(_nl_escape_json "$tags")" \
        "$ts" \
        "$meta_json")

    curl -sf -X POST "$url" \
        -H "Content-Type: application/json" \
        -H "X-NOTILENS-KEY: $secret" \
        -H "User-Agent: NotiLens-SDK/$VERSION" \
        -d "$payload" \
        --max-time 10 \
        -o /dev/null || true

    sleep 0.3
}

_nl_send_event() {
    event="$1"; message="$2"
    # Parse flags from remaining args
    agent=""; task_id=""; ev_type=""; is_actionable=""
    image_url=""; open_url=""; download_url=""; tags=""
    shift 2
    while [ $# -gt 0 ]; do
        case "$1" in
            --agent)         agent="$2";        shift 2 ;;
            --task)          task_id="$2";      shift 2 ;;
            --type)          ev_type="$2";      shift 2 ;;
            --image_url)     image_url="$2";    shift 2 ;;
            --open_url)      open_url="$2";     shift 2 ;;
            --download_url)  download_url="$2"; shift 2 ;;
            --tags)          tags="$2";         shift 2 ;;
            --is_actionable) is_actionable="$2";shift 2 ;;
            *) shift ;;
        esac
    done

    if [ -z "$agent" ]; then
        printf 'Error: --agent is required\n' >&2; return 1
    fi

    # Resolve credentials: env vars → config file
    token="${NOTILENS_TOKEN:-}"
    secret="${NOTILENS_SECRET:-}"
    if [ -z "$token" ] || [ -z "$secret" ]; then
        if ! _nl_get_agent "$agent"; then
            printf 'Error: Agent "%s" not configured. Run: notilens init --agent %s --token TOKEN --secret SECRET\n' "$agent" "$agent" >&2
            return 1
        fi
        [ -z "$token"  ] && token="$_NL_TOKEN"
        [ -z "$secret" ] && secret="$_NL_SECRET"
    fi

    [ -z "$task_id" ] && task_id="task_$(_nl_now_ms)"

    _nl_send "$event" "$message" "$agent" "$task_id" "$token" "$secret" \
             "$ev_type" "$is_actionable" "$image_url" "$open_url" "$download_url" "$tags"
}

# ── Commands ──────────────────────────────────────────────────────────────────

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
        printf '✔ Agent "%s" saved\n' "$agent"
        ;;

    agents)
        agents=$(_nl_list_agents)
        [ -z "$agents" ] && printf 'No agents configured.\n' || printf '%s\n' "$agents"
        ;;

    remove-agent)
        [ -z "$1" ] && printf 'Usage: notilens remove-agent <agent>\n' >&2 && return 1
        _nl_remove_agent "$1" && printf '✔ Agent "%s" removed\n' "$1" || printf 'Agent "%s" not found\n' "$1" >&2
        ;;

    task.start)
        agent=""; task_id=""
        while [ $# -gt 0 ]; do
            case "$1" in --agent) agent="$2"; shift 2 ;; --task) task_id="$2"; shift 2 ;; *) shift ;; esac
        done
        [ -z "$agent" ]   && printf 'Error: --agent is required\n' >&2 && return 1
        [ -z "$task_id" ] && task_id="task_$(_nl_now_ms)"
        sf=$(_nl_state_file "$agent" "$task_id")
        _nl_write_state "$sf" agent "$agent" task "$task_id" start_time "$(_nl_now_ms)" retry_count 0 loop_count 0
        _nl_send_event "task.started" "Task started" --agent "$agent" --task "$task_id"
        printf '▶  Started: %s | %s\n' "$agent" "$task_id"
        ;;

    task.progress)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")"
        _nl_send_event "task.progress" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        printf '⏳ Progress: %s | %s\n' "$_AGENT" "$_TASK_ID"
        ;;

    task.loop)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        count=$(( $(_nl_get_state_val "$sf" loop_count) + 1 ))
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")" loop_count "$count"
        _nl_send_event "task.loop" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        printf '🔄 Loop (%s): %s | %s\n' "$count" "$_AGENT" "$_TASK_ID"
        ;;

    task.retry)
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        count=$(( $(_nl_get_state_val "$sf" retry_count) + 1 ))
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")" retry_count "$count"
        _nl_send_event "task.retry" "Retrying task" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        printf '🔁 Retry: %s | %s\n' "$_AGENT" "$_TASK_ID"
        ;;

    task.stop)
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        dur=$(_nl_calc_duration "$sf")
        _nl_update_state "$sf" duration_ms "$dur"
        _nl_send_event "task.stopped" "Task stopped" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        printf '⏹  Stopped: %s | %s (%s ms)\n' "$_AGENT" "$_TASK_ID" "$dur"
        ;;

    task.error)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")" last_error "$msg"
        _nl_send_event "task.error" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        printf '❌ Error: %s\n' "$msg" >&2
        ;;

    task.fail)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")"
        _nl_send_event "task.failed" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        _nl_delete_state "$sf"
        printf '💥 Failed: %s | %s\n' "$_AGENT" "$_TASK_ID"
        ;;

    task.timeout)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")"
        _nl_send_event "task.timeout" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        _nl_delete_state "$sf"
        printf '⏰ Timeout: %s | %s\n' "$_AGENT" "$_TASK_ID"
        ;;

    task.cancel)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")"
        _nl_send_event "task.cancelled" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        _nl_delete_state "$sf"
        printf '🚫 Cancelled: %s | %s\n' "$_AGENT" "$_TASK_ID"
        ;;

    task.terminate)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")"
        _nl_send_event "task.terminated" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        _nl_delete_state "$sf"
        printf '⚠  Terminated: %s | %s\n' "$_AGENT" "$_TASK_ID"
        ;;

    task.complete)
        msg="$1"; shift
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        _nl_update_state "$sf" duration_ms "$(_nl_calc_duration "$sf")"
        _nl_send_event "task.completed" "$msg" --agent "$_AGENT" --task "$_TASK_ID" "$@"
        _nl_delete_state "$sf"
        printf '✅ Completed: %s | %s\n' "$_AGENT" "$_TASK_ID"
        ;;

    metric)
        # metric key=value [key=value ...] --agent <agent> --task <id>
        metrics=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --*) break ;;
                *=*) metrics="$metrics $1"; shift ;;
                *) shift ;;
            esac
        done
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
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
print("📊 Metrics:", ", ".join(f"{k}={v}" for k,v in m.items()))
EOF
        fi
        ;;

    metric.reset)
        key=""
        case "$1" in --*) ;; *) key="$1"; shift ;; esac
        _nl_parse_agent_task "$@"; sf=$(_nl_state_file "$_AGENT" "$_TASK_ID")
        if command -v python3 >/dev/null 2>&1; then
            python3 - "$sf" "$key" <<'EOF'
import json, sys
path, key = sys.argv[1], sys.argv[2]
try:
    with open(path) as f: d = json.load(f)
except: d = {}
if key:
    d.setdefault("metrics", {}).pop(key, None)
    print(f"📊 Metric '{key}' reset")
else:
    d["metrics"] = {}
    print("📊 All metrics reset")
with open(path, "w") as f: json.dump(d, f, indent=2)
EOF
        fi
        ;;

    output.generate) msg="$1"; shift; _nl_send_event "output.generated" "$msg" "$@" ;;
    output.fail)     msg="$1"; shift; _nl_send_event "output.failed"    "$msg" "$@" ;;
    input.required)  msg="$1"; shift; _nl_send_event "input.required"   "$msg" "$@" ;;
    input.approve)   msg="$1"; shift; _nl_send_event "input.approved"   "$msg" "$@" ;;
    input.reject)    msg="$1"; shift; _nl_send_event "input.rejected"   "$msg" "$@" ;;

    emit)
        event="$1"; msg="$2"; shift 2
        _nl_send_event "$event" "$msg" "$@"
        printf '📡 Event emitted: %s\n' "$event"
        ;;

    version) printf 'NotiLens v%s\n' "$VERSION" ;;

    *)
        cat <<USAGE
Usage:
  notilens init --agent <name> --token <token> --secret <secret>
  notilens agents
  notilens remove-agent <agent>

Task Lifecycle:
  notilens task.start     --agent <agent> [--task <id>]
  notilens task.progress  "msg" --agent <agent> [--task <id>]
  notilens task.loop      "msg" --agent <agent> [--task <id>]
  notilens task.retry           --agent <agent> [--task <id>]
  notilens task.stop            --agent <agent> [--task <id>]
  notilens task.error     "msg" --agent <agent> [--task <id>]
  notilens task.fail      "msg" --agent <agent> [--task <id>]
  notilens task.timeout   "msg" --agent <agent> [--task <id>]
  notilens task.cancel    "msg" --agent <agent> [--task <id>]
  notilens task.terminate "msg" --agent <agent> [--task <id>]
  notilens task.complete  "msg" --agent <agent> [--task <id>]

Output / Input:
  notilens output.generate "msg" --agent <agent> [--task <id>]
  notilens output.fail     "msg" --agent <agent> [--task <id>]
  notilens input.required  "msg" --agent <agent> [--task <id>]
  notilens input.approve   "msg" --agent <agent> [--task <id>]
  notilens input.reject    "msg" --agent <agent> [--task <id>]

Metrics:
  notilens metric       tokens=512 cost=0.003 --agent <agent> --task <id>
  notilens metric.reset tokens               --agent <agent> --task <id>
  notilens metric.reset                      --agent <agent> --task <id>

Generic:
  notilens emit <event> "msg" --agent <agent>

Options:
  --agent <name>         --task <id>
  --type success|warning|urgent|info
  --image_url <url>      --open_url <url>      --download_url <url>
  --tags "tag1,tag2"     --is_actionable true|false

Other:
  notilens version
USAGE
        ;;
    esac
}

# ── Helper: extract --agent and --task from args ──────────────────────────────

_nl_parse_agent_task() {
    _AGENT=""; _TASK_ID=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --agent) _AGENT="$2";   shift 2 ;;
            --task)  _TASK_ID="$2"; shift 2 ;;
            *) shift ;;
        esac
    done
    [ -z "$_AGENT" ]   && printf 'Error: --agent is required\n' >&2 && return 1
    [ -z "$_TASK_ID" ] && _TASK_ID="task_$(_nl_now_ms)"
}

# ── Standalone CLI entrypoint ─────────────────────────────────────────────────

# If run directly (not sourced), invoke notilens with all args
if [ "$(basename "$0")" = "notilens.sh" ] || [ "$(basename "$0")" = "notilens" ]; then
    notilens "$@"
fi
