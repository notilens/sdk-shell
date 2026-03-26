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
```

Or use env vars (no config needed):
```bash
export NOTILENS_TOKEN=your-token
export NOTILENS_SECRET=your-secret
```

## Usage

```bash
# Task lifecycle
notilens task.start     --agent my-agent --task job-123
notilens task.progress  "Fetching data"  --agent my-agent --task job-123
notilens task.loop      "Item 5/100"     --agent my-agent --task job-123
notilens task.retry                      --agent my-agent --task job-123
notilens task.stop                       --agent my-agent --task job-123
notilens task.error     "Quota hit"      --agent my-agent --task job-123
notilens task.fail      "Fatal error"    --agent my-agent --task job-123
notilens task.timeout   "Timed out"      --agent my-agent --task job-123
notilens task.cancel    "Cancelled"      --agent my-agent --task job-123
notilens task.terminate "Force stop"     --agent my-agent --task job-123
notilens task.complete  "Done!"          --agent my-agent --task job-123

# Output / Input
notilens output.generate "Report ready"  --agent my-agent --task job-123
notilens output.fail     "Render failed" --agent my-agent --task job-123
notilens input.required  "Approve?"      --agent my-agent --task job-123
notilens input.approve   "Approved"      --agent my-agent --task job-123
notilens input.reject    "Rejected"      --agent my-agent --task job-123

# Metrics
notilens metric       tokens=512 cost=0.003 --agent my-agent --task job-123
notilens metric.reset tokens               --agent my-agent --task job-123
notilens metric.reset                      --agent my-agent --task job-123

# Generic
notilens emit my.event "Something happened" --agent my-agent

# Agents
notilens agents
notilens remove-agent my-agent
notilens version
```

## CI/CD Example (GitHub Actions)

```yaml
- name: Notify task start
  run: |
    curl -fsSL https://raw.githubusercontent.com/notilens/sdk-shell/main/notilens.sh | sh -s -- \
      task.start --agent my-agent --task ${{ github.run_id }}

- name: Run job
  run: ./my-job.sh

- name: Notify complete
  run: |
    curl -fsSL https://raw.githubusercontent.com/notilens/sdk-shell/main/notilens.sh | sh -s -- \
      task.complete "Build passed" --agent my-agent --task ${{ github.run_id }}
```

## Source in a Script

```bash
#!/bin/sh
. ./notilens.sh

TASK=$(notilens task.start --agent my-agent)
notilens task.progress "Working..." --agent my-agent --task "$TASK"
notilens task.complete "Done!"      --agent my-agent --task "$TASK"
```

## Requirements

- `sh` / `bash` / `zsh`
- `curl`
- `python3` (optional, for state/metrics — falls back gracefully without it)
