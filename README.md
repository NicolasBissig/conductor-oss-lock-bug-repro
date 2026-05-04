# Reproduction: SUB_WORKFLOW parent stalls with postgres execution lock

## Bug summary

When `conductor.workflow-execution-lock.type` is set to `postgres` (or any non-reentrant lock),
a parent workflow containing a `SUB_WORKFLOW` task stalls permanently after the sub-workflow
completes. The sweeper logs repeat every ~10–30 s:

```
INFO WorkflowSweeper : Running sweeper for workflow <id>
INFO WorkflowSweeper : can't get a lock on <id>, will try after 30 seconds
```

**Root cause:** `WorkflowSweeper.sweep()` acquires the execution lock, then calls
`workflowExecutor.decide()` which internally calls `acquireLock()` again. Postgres advisory
locks are non-reentrant, so the second acquisition returns `false`. `decide()` returns `null`,
which `sweep()` treats as external contention and re-queues the workflow with a backoff delay —
forever.

## Workflow structure

```
parent_workflow
  ├─ before_task  (SIMPLE)
  ├─ call_child   (SUB_WORKFLOW → child_workflow)
  │    └─ child_task  (SIMPLE)
  └─ after_task   (SIMPLE)   ← never reached due to the bug
```

## Prerequisites

- Docker + Docker Compose
- Python 3.8+
- `curl`, `jq` (optional, for manual inspection)

## Reproduce the bug

```bash
chmod +x reproduce.sh
./reproduce.sh
```

The script:
1. Starts Postgres + Conductor (with postgres lock enabled) via docker-compose
2. Registers task and workflow definitions
3. Starts a minimal Python worker that auto-completes all SIMPLE tasks
4. Starts the parent workflow and polls its status for 120 s
5. Prints **BUG CONFIRMED** if the workflow is still `RUNNING` after 120 s

Expected output (buggy):
```
[HH:MM:SS] status = RUNNING
[HH:MM:SS] status = RUNNING
...
╔══════════════════════════════════════════════════════════╗
║  BUG CONFIRMED: parent workflow is still RUNNING after   ║
║  120 s. Sub-workflow completed but parent is stalled.    ║
╚══════════════════════════════════════════════════════════╝
```

Conductor logs confirm the loop:
```bash
docker compose logs -f conductor | grep -E "sweeper|lock"
```
```
WorkflowSweeper : Running sweeper for workflow <id>
WorkflowSweeper : can't get a lock on <id>, will try after 30 seconds
```

## Confirm the fix (workaround)

Pass `--fix` to disable the postgres lock (single-node workaround):

```bash
./reproduce.sh --fix
```

The workflow completes in < 30 s.

## Suggested upstream fix

Remove the redundant lock pre-acquisition from `WorkflowSweeper.sweep()`.
`decide()` already handles its own locking — the extra acquire in `sweep()` is what causes the
deadlock with non-reentrant backends.

```java
// WorkflowSweeper.sweep() — remove these lines:
if (!executionLockService.acquireLock(workflowId)) {
    log.error("Couldn't acquire lock to sweep workflow {}", workflowId);
    return;
}
// ... and the corresponding finally { executionLockService.releaseLock(workflowId); }
```

## Cleanup

```bash
docker compose down -v
```
