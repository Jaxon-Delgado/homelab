"""Applies a policy Decision: flock, tfvars, terraform, ansible.

One injectable subprocess seam (``run_cmd``, defaulting to
``subprocess.run``) so tests can record/assert calls without touching a
real shell, terraform, or ansible.
"""

from __future__ import annotations

import fcntl
import json
import logging
import os
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from concourse_autoscaler.concourse_api import ConcourseApi
from concourse_autoscaler.config import Config
from concourse_autoscaler.policy import Decision, desired_elastic_workers

logger = logging.getLogger(__name__)

LOCK_FILENAME = ".autoscaler.lock"
TFVARS_RELATIVE_PATH = Path("terraform") / "worker_count.auto.tfvars"

RunCmd = Callable[..., subprocess.CompletedProcess]


class RunnerError(Exception):
    """Raised when a terraform/ansible subprocess exits non-zero."""


@dataclass(frozen=True)
class RunResult:
    """Outcome of one ``run_once`` call, for logging / exit-code decisions."""

    executed: bool
    decision: Decision | None
    reason: str


# -- paths --------------------------------------------------------------


def lock_file_path(repo_dir: Path) -> Path:
    return repo_dir / LOCK_FILENAME


def tfvars_file_path(repo_dir: Path) -> Path:
    return repo_dir / TFVARS_RELATIVE_PATH


def elastic_worker_name(index: int) -> str:
    return f"worker-elastic-{index}"


# -- state file (idle-poll counter) --------------------------------------


def load_idle_polls(state_file: Path) -> int:
    try:
        with state_file.open("r") as f:
            data = json.load(f)
        return int(data.get("idle_polls", 0))
    except (FileNotFoundError, json.JSONDecodeError, ValueError, TypeError):
        return 0


def save_idle_polls(state_file: Path, idle_polls: int) -> None:
    state_file.parent.mkdir(parents=True, exist_ok=True)
    tmp = state_file.with_name(state_file.name + ".tmp")
    with tmp.open("w") as f:
        json.dump({"idle_polls": idle_polls}, f)
    tmp.replace(state_file)


# -- tfvars ---------------------------------------------------------------


def read_current_worker_count(repo_dir: Path) -> int:
    """Read the elastic worker count Terraform is currently holding.

    Terraform's `worker_count.auto.tfvars` (written by a previous autoscaler
    run, or absent on first run) is the source of truth for "current" — not
    live Concourse worker registration, which lags VM boot/Ansible.
    """
    path = tfvars_file_path(repo_dir)
    if not path.exists():
        return 0
    for line in path.read_text().splitlines():
        line = line.strip()
        if line.startswith("worker_count"):
            _, _, value = line.partition("=")
            value = value.strip()
            try:
                return int(value)
            except ValueError:
                return 0
    return 0


def write_worker_count_tfvars(repo_dir: Path, count: int) -> Path:
    path = tfvars_file_path(repo_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"worker_count = {count}\n")
    return path


# -- subprocess command builders ------------------------------------------


def terraform_apply_cmd(repo_dir: Path) -> list[str]:
    return [
        "terraform",
        f"-chdir={repo_dir / 'terraform'}",
        "apply",
        "-auto-approve",
        "-input=false",
    ]


def ansible_provision_workers_cmd(repo_dir: Path) -> list[str]:
    inventory = repo_dir / "ansible" / "inventory" / "hosts.ini"
    playbook = repo_dir / "ansible" / "site.yml"
    return [
        "ansible-playbook",
        "-i",
        str(inventory),
        str(playbook),
        "--limit",
        "workers",
    ]


def _run(run_cmd: RunCmd, args: list[str]) -> None:
    logger.info("running: %s", " ".join(args))
    result = run_cmd(args, capture_output=True, text=True)
    returncode = getattr(result, "returncode", 0)
    if returncode != 0:
        stderr = (getattr(result, "stderr", "") or "")[:500]
        raise RunnerError(
            f"command failed (exit {returncode}): {' '.join(args)}\n{stderr}"
        )


# -- worker land/prune helpers ---------------------------------------------


def land_excess_workers(api: ConcourseApi, current: int, target: int) -> list[str]:
    """Best-effort land the highest-index elastic workers being removed.

    Terraform's `count.index` ordering (Contract C1) guarantees scale-down
    always removes the highest-index VM(s) first, so we land the same names
    before applying.
    """
    names = [elastic_worker_name(i) for i in range(target, current)]
    for name in names:
        api.land_worker(name)
    return names


def prune_stale_workers(api: ConcourseApi) -> list[str]:
    pruned = []
    for worker in api.get_workers():
        if worker.state in ("stalled", "landed"):
            api.prune_worker(worker.name)
            pruned.append(worker.name)
    return pruned


# -- orchestration ----------------------------------------------------------


def run_once(cfg: Config, api: ConcourseApi, run_cmd: RunCmd = subprocess.run) -> RunResult:
    """Acquire the run lock and, if uncontended, execute one poll-and-scale cycle."""
    lock_path = lock_file_path(cfg.repo_dir)
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    lock_fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o644)
    try:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            logger.info("another run in progress, exiting cleanly")
            return RunResult(executed=False, decision=None, reason="another run in progress")

        return _run_locked(cfg, api, run_cmd)
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        finally:
            os.close(lock_fd)


def _run_locked(cfg: Config, api: ConcourseApi, run_cmd: RunCmd) -> RunResult:
    idle_polls = load_idle_polls(cfg.state_file)
    current = read_current_worker_count(cfg.repo_dir)

    counts = api.get_builds()
    decision = desired_elastic_workers(counts.pending, counts.started, current, idle_polls, cfg)
    logger.info("policy decision: %s", decision.reason)

    if cfg.dry_run:
        _log_dry_run(cfg, decision, current)
        return RunResult(executed=False, decision=decision, reason="dry-run: no changes applied")

    save_idle_polls(cfg.state_file, decision.new_idle_polls)

    if decision.target == current:
        logger.info("no scaling change (holding at %d)", current)
        return RunResult(executed=True, decision=decision, reason="no scaling change")

    if decision.target > current:
        _scale_up(cfg, run_cmd, decision.target)
    else:
        _scale_down(cfg, api, run_cmd, current, decision.target)

    return RunResult(executed=True, decision=decision, reason="scaled")


def _log_dry_run(cfg: Config, decision: Decision, current: int) -> None:
    tfvars_path = tfvars_file_path(cfg.repo_dir)
    if decision.target == current:
        logger.info("[dry-run] no scaling change, would hold idle_polls at %d", decision.new_idle_polls)
        return

    logger.info(
        "[dry-run] would write '%s' -> %s", f"worker_count = {decision.target}", tfvars_path
    )
    logger.info("[dry-run] would run: %s", " ".join(terraform_apply_cmd(cfg.repo_dir)))
    if decision.target > current:
        logger.info(
            "[dry-run] would run: %s", " ".join(ansible_provision_workers_cmd(cfg.repo_dir))
        )
    else:
        names = [elastic_worker_name(i) for i in range(decision.target, current)]
        logger.info("[dry-run] would land worker(s): %s", ", ".join(names))
        logger.info("[dry-run] would prune stalled/landed workers after apply")


def _scale_up(cfg: Config, run_cmd: RunCmd, target: int) -> None:
    write_worker_count_tfvars(cfg.repo_dir, target)
    _run(run_cmd, terraform_apply_cmd(cfg.repo_dir))
    _run(run_cmd, ansible_provision_workers_cmd(cfg.repo_dir))


def _scale_down(cfg: Config, api: ConcourseApi, run_cmd: RunCmd, current: int, target: int) -> None:
    land_excess_workers(api, current, target)
    write_worker_count_tfvars(cfg.repo_dir, target)
    _run(run_cmd, terraform_apply_cmd(cfg.repo_dir))
    prune_stale_workers(api)
