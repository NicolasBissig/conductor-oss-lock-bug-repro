#!/usr/bin/env python3
"""
Minimal worker: polls all three SIMPLE task types and immediately completes them.
Install dep: pip install conductor-python
"""
import os
import time
from conductor.client.http.api_client import ApiClient
from conductor.client.configuration.configuration import Configuration
from conductor.client.worker.worker import Worker
from conductor.client.automator.task_handler import TaskHandler
from conductor.client.http.models import Task, TaskResult, TaskResultStatus

BASE_URL = os.getenv("CONDUCTOR_BASE_URL", "http://localhost:8080")
TASK_NAMES = ["before_task", "child_task", "after_task"]


def make_worker(task_name: str):
    def execute(task: Task) -> TaskResult:
        print(f"[worker] completing {task_name} (taskId={task.task_id})")
        result = TaskResult(task_id=task.task_id, workflow_instance_id=task.workflow_instance_id, worker_id="repro-worker")
        result.status = TaskResultStatus.COMPLETED
        result.output_data = {"result": "ok"}
        return result

    return Worker(task_definition_name=task_name, execute_function=execute, poll_interval=0.5)


if __name__ == "__main__":
    config = Configuration(base_url=BASE_URL)
    api_client = ApiClient(configuration=config)
    workers = [make_worker(name) for name in TASK_NAMES]
    with TaskHandler(workers, configuration=config) as handler:
        print(f"[worker] polling for: {TASK_NAMES}")
        handler.start_processes()
        try:
            while True:
                time.sleep(1)
        except KeyboardInterrupt:
            print("[worker] stopped")
