# NotiLens Shell SDK

Zero-dependency shell script for [NotiLens](https://notilens.com). Works in any shell environment — CI/CD pipelines, bash scripts, Docker containers. Requires only `curl` and `sh`.

## Install

**Option 1 — Download directly:**
```bash
curl -fsSL https://raw.githubusercontent.com/notilens/sdk-shell/main/notilens.sh -o notilens.sh
chmod +x notilens.sh
```

**Option 2 — Install globally:**
```bash
curl -fsSL https://raw.githubusercontent.com/notilens/sdk-shell/main/notilens.sh \
  -o /usr/local/bin/notilens && chmod +x /usr/local/bin/notilens
```

**Option 3 — Source in your script:**
```bash
source notilens.sh
# Now use notilens as a function
```

## Configure

```bash
notilens init --agent my-agent --token TOKEN --secret SECRET
notilens agents
notilens remove-agent my-agent
```

Or use env vars (no config needed):
```bash
export NOTILENS_TOKEN=your-token
export NOTILENS_SECRET=your-secret
```

## Usage

`--task` is a semantic label (e.g. `email`, `report`). Each `task.start` creates an isolated run internally — concurrent executions of the same label never conflict.

```bash
# Task lifecycle
notilens task.queue                      --agent my-agent --task email
notilens task.start                      --agent my-agent --task email
notilens task.progress  "Fetching data"  --agent my-agent --task email
notilens task.loop      "Item 5/100"     --agent my-agent --task email
notilens task.retry                      --agent my-agent --task email
notilens task.pause     "Rate limited"   --agent my-agent --task email
notilens task.resume    "Resuming"       --agent my-agent --task email
notilens task.wait      "Awaiting tool"  --agent my-agent --task email
notilens task.stop                       --agent my-agent --task email
notilens task.error     "Quota hit"      --agent my-agent --task email
notilens task.fail      "Fatal error"    --agent my-agent --task email
notilens task.timeout   "Timed out"      --agent my-agent --task email
notilens task.cancel    "Cancelled"      --agent my-agent --task email
notilens task.terminate "Force stop"     --agent my-agent --task email
notilens task.complete  "Done!"          --agent my-agent --task email

# Output / Input
notilens output.generate "Report ready"  --agent my-agent --task email
notilens output.fail     "Render failed" --agent my-agent --task email
notilens input.required  "Approve?"      --agent my-agent --task email
notilens input.approve   "Approved"      --agent my-agent --task email
notilens input.reject    "Rejected"      --agent my-agent --task email

# Metrics
notilens metric       tokens=512 cost=0.003 --agent my-agent --task email
notilens metric.reset tokens               --agent my-agent --task email
notilens metric.reset                      --agent my-agent --task email

# Generic
notilens track my.event "Something happened" --agent my-agent

# Agents
notilens agents
notilens remove-agent my-agent
notilens version
```

`task.start` prints the internal `run_id` to stdout.

## Automatic Timing

NotiLens automatically tracks task timing. These fields are included in every notification's `meta` payload when non-zero:

| Field | Description |
|-------|-------------|
| `total_duration_ms` | Wall-clock time since `task.start` |
| `queue_ms` | Time between `task.queue` and `task.start` |
| `pause_ms` | Cumulative time spent paused |
| `wait_ms` | Cumulative time spent waiting |
| `active_ms` | Active time (`total − pause − wait`) |

## Full Example

```bash
#!/bin/sh
. ./notilens.sh   # or: source /usr/local/bin/notilens

notilens task.start --agent my-agent --task email

notilens task.progress "Fetching recipients..." --agent my-agent --task email
notilens metric tokens=512 --agent my-agent --task email

notilens output.generate "Email ready" --agent my-agent --task email
notilens task.complete "All done!" --agent my-agent --task email
```

## CI/CD Example (GitHub Actions)

```yaml
- name: Notify task start
  run: |
    notilens task.start --agent my-agent --task build \
      --agent my-agent
  env:
    NOTILENS_TOKEN: ${{ secrets.NOTILENS_TOKEN }}
    NOTILENS_SECRET: ${{ secrets.NOTILENS_SECRET }}

- name: Run job
  run: ./my-job.sh

- name: Notify complete
  run: notilens task.complete "Build passed" --agent my-agent --task build
  env:
    NOTILENS_TOKEN: ${{ secrets.NOTILENS_TOKEN }}
    NOTILENS_SECRET: ${{ secrets.NOTILENS_SECRET }}
```

## Capture run_id

```bash
#!/bin/sh
. ./notilens.sh

RUN_ID=$(notilens task.start --agent my-agent --task report)
echo "Started run: $RUN_ID"

# Subsequent commands find the run automatically via the label
notilens task.progress "Working..." --agent my-agent --task report
notilens task.complete "Done!" --agent my-agent --task report
```

## Requirements

- `sh` / `bash` / `zsh`
- `curl`
- `python3` (recommended — used for state tracking, JSON building, and metrics)
