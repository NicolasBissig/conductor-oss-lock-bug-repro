#!/usr/bin/env bash
# Reproduces: SUB_WORKFLOW parent stalls permanently when postgres execution lock is enabled.
# Usage: ./reproduce.sh [--fix]   (--fix switches to noop_lock to confirm the workflow completes)
set -uo pipefail   # intentionally NO -e: poll loop must survive transient curl/parse errors

BASE="http://localhost:8080/api"
HEALTH="http://localhost:8080/health"
FIX="${1:-}"

# ── 1. Start stack ────────────────────────────────────────────────────────────
echo "==> Tearing down any previous run..."
docker compose down -v --remove-orphans 2>/dev/null || true

echo "==> Starting docker-compose stack..."
if [ -n "$FIX" ]; then
  # Write a temporary override that disables the postgres lock
  cat > docker-compose.override.yml <<'EOF'
services:
  conductor:
    environment:
      CONDUCTOR_APP_WORKFLOWEXECUTIONLOCKENABLED: "false"
      CONDUCTOR_WORKFLOW_EXECUTION_LOCK_TYPE: noop_lock
EOF
  echo "    [FIX mode] postgres lock disabled via override file."
else
  rm -f docker-compose.override.yml
fi

docker compose up -d --build

echo "==> Waiting for Conductor to be healthy (up to 3 min)..."
for i in $(seq 1 36); do
  curl -sf "$HEALTH" > /dev/null 2>&1 && break
  printf "."
  sleep 5
done
echo ""
curl -sf "$HEALTH" > /dev/null || { echo "ERROR: Conductor not healthy after 3 min"; exit 1; }
echo "    Conductor is up."

# ── 2. Register task definitions ──────────────────────────────────────────────
echo "==> Registering task and workflow definitions..."
curl -sf -X POST "$BASE/metadata/taskdefs" \
  -H "Content-Type: application/json" \
  -d '[{"name":"before_task","retryCount":0,"timeoutSeconds":60,"responseTimeoutSeconds":60},
       {"name":"child_task", "retryCount":0,"timeoutSeconds":60,"responseTimeoutSeconds":60},
       {"name":"after_task", "retryCount":0,"timeoutSeconds":60,"responseTimeoutSeconds":60}]'

curl -sf -X POST "$BASE/metadata/workflow" \
  -H "Content-Type: application/json" \
  -d @workflows/child_workflow.json

curl -sf -X POST "$BASE/metadata/workflow" \
  -H "Content-Type: application/json" \
  -d @workflows/parent_workflow.json

# ── 3. Start the parent workflow ──────────────────────────────────────────────
echo "==> Starting parent_workflow..."
WF_ID=$(curl -sf -X POST "$BASE/workflow/parent_workflow" \
  -H "Content-Type: application/json" \
  -d '{}' | tr -d '"')
echo "    Workflow ID: $WF_ID"

# ── 4. Observe ────────────────────────────────────────────────────────────────
echo ""
echo "==> Polling workflow status for 120 s..."
echo "    BUG:  status stays RUNNING, WorkflowSweeper logs 'can't get a lock'"
echo "    GOOD: status reaches COMPLETED within ~30 s"
echo ""

STATUS="RUNNING"
DEADLINE=$((SECONDS + 120))
while [ $SECONDS -lt $DEADLINE ]; do
  RAW=$(curl -sf "$BASE/workflow/$WF_ID" 2>/dev/null) || { sleep 5; continue; }
  STATUS=$(echo "$RAW" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])" 2>/dev/null) || { sleep 5; continue; }
  echo "  [$(date +%H:%M:%S)] status = $STATUS"
  if [ "$STATUS" = "COMPLETED" ] || [ "$STATUS" = "FAILED" ] || [ "$STATUS" = "TERMINATED" ]; then
    break
  fi
  sleep 5
done

echo ""
if [ "$STATUS" = "RUNNING" ]; then
  echo "╔══════════════════════════════════════════════════════════╗"
  echo "║  BUG CONFIRMED: parent workflow is still RUNNING after   ║"
  echo "║  120 s. Sub-workflow completed but parent is stalled.    ║"
  echo "║  Conductor logs: docker compose logs conductor | grep -i sweeper ║"
  echo "╚══════════════════════════════════════════════════════════╝"
  exit 1
else
  echo "✓ Workflow finished: $STATUS (no stall observed)."
fi

rm -f docker-compose.override.yml
