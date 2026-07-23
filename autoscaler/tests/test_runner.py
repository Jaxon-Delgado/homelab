from __future__ import annotations

import fcntl
import os
import subprocess
from pathlib import Path

import pytest

from concourse_autoscaler import runner
from concourse_autoscaler.concourse_api import BuildCounts, Worker
from concourse_autoscaler.runner import RunnerError


class FakeApi:
    """Stand-in for ConcourseApi — no network, records what was called."""

    def __init__(self, pending: int = 0, started: int = 0, workers=None):
        self.pending = pending
        self.started = started
        self.workers = list(workers) if workers is not None else []
        self.landed: list[str] = []
        self.pruned: list[str] = []
        self.get_builds_calls = 0
        self.get_workers_calls = 0

    def get_builds(self) -> BuildCounts:
        self.get_builds_calls += 1
        return BuildCounts(pending=self.pending, started=self.started)

    def get_workers(self) -> list[Worker]:
        self.get_workers_calls += 1
        return list(self.workers)

    def land_worker(self, name: str) -> None:
        self.landed.append(name)

    def prune_worker(self, name: str) -> None:
        self.pruned.append(name)


class ExplodingApi:
    """Fails the test loudly if any method is invoked."""

    def get_builds(self):
        raise AssertionError("get_builds should not have been called")

    def get_workers(self):
        raise AssertionError("get_workers should not have been called")

    def land_worker(self, name):
        raise AssertionError("land_worker should not have been called")

    def prune_worker(self, name):
        raise AssertionError("prune_worker should not have been called")


class RecordingRunCmd:
    def __init__(self, returncode: int = 0, stderr: str = ""):
        self.calls: list[list[str]] = []
        self.returncode = returncode
        self.stderr = stderr

    def __call__(self, args, **kwargs):
        self.calls.append(list(args))
        return subprocess.CompletedProcess(args, self.returncode, stdout="", stderr=self.stderr)


def exploding_run_cmd(args, **kwargs):
    raise AssertionError(f"run_cmd should not have been called, got: {args}")


# -- tfvars ---------------------------------------------------------------


def test_write_worker_count_tfvars_exact_content(tmp_path: Path):
    path = runner.write_worker_count_tfvars(tmp_path, 2)
    assert path == tmp_path / "terraform" / "worker_count.auto.tfvars"
    assert path.read_text() == "worker_count = 2\n"


def test_read_current_worker_count_missing_file_defaults_zero(tmp_path: Path):
    assert runner.read_current_worker_count(tmp_path) == 0


def test_read_current_worker_count_parses_existing_file(tmp_path: Path):
    tfvars = tmp_path / "terraform" / "worker_count.auto.tfvars"
    tfvars.parent.mkdir(parents=True)
    tfvars.write_text("worker_count = 3\n")
    assert runner.read_current_worker_count(tmp_path) == 3


# -- idle-poll state file ---------------------------------------------------


def test_idle_polls_state_roundtrip(tmp_path: Path):
    state_file = tmp_path / "state.json"
    runner.save_idle_polls(state_file, 4)
    assert runner.load_idle_polls(state_file) == 4


def test_load_idle_polls_missing_file_defaults_zero(tmp_path: Path):
    assert runner.load_idle_polls(tmp_path / "missing.json") == 0


def test_load_idle_polls_corrupt_file_defaults_zero(tmp_path: Path):
    state_file = tmp_path / "state.json"
    state_file.write_text("not json")
    assert runner.load_idle_polls(state_file) == 0


# -- lock contention ---------------------------------------------------------


def test_lock_contention_returns_cleanly(make_config, tmp_path: Path):
    cfg = make_config(repo_dir=tmp_path)
    lock_path = runner.lock_file_path(cfg.repo_dir)
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR)
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    try:
        result = runner.run_once(cfg, ExplodingApi(), run_cmd=exploding_run_cmd)
        assert result.executed is False
        assert result.decision is None
        assert "in progress" in result.reason
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


# -- dry run -----------------------------------------------------------------


def test_dry_run_makes_zero_subprocess_calls_and_writes_no_files(make_config, tmp_path: Path):
    cfg = make_config(repo_dir=tmp_path, dry_run=True)
    api = FakeApi(pending=2, started=0)
    run_cmd = RecordingRunCmd()

    result = runner.run_once(cfg, api, run_cmd=run_cmd)

    assert result.executed is False
    assert run_cmd.calls == []
    assert not (tmp_path / "terraform" / "worker_count.auto.tfvars").exists()
    assert not cfg.state_file.exists()


def test_dry_run_with_no_scaling_change_still_no_ops(make_config, tmp_path: Path):
    cfg = make_config(repo_dir=tmp_path, dry_run=True)
    api = FakeApi(pending=0, started=3)  # busy -> hold
    run_cmd = RecordingRunCmd()

    result = runner.run_once(cfg, api, run_cmd=run_cmd)

    assert result.executed is False
    assert run_cmd.calls == []
    assert not cfg.state_file.exists()


# -- scale up ------------------------------------------------------------------


def test_scale_up_writes_tfvars_then_runs_terraform_then_ansible(make_config, tmp_path: Path):
    cfg = make_config(repo_dir=tmp_path, max_workers=3)
    api = FakeApi(pending=2, started=0)
    run_cmd = RecordingRunCmd()

    result = runner.run_once(cfg, api, run_cmd=run_cmd)

    assert result.executed is True
    assert result.decision.target == 2
    tfvars = tmp_path / "terraform" / "worker_count.auto.tfvars"
    assert tfvars.read_text() == "worker_count = 2\n"

    assert len(run_cmd.calls) == 2
    assert run_cmd.calls[0][0] == "terraform"
    assert "apply" in run_cmd.calls[0]
    assert run_cmd.calls[1][0] == "ansible-playbook"
    assert "--limit" in run_cmd.calls[1] and "workers" in run_cmd.calls[1]

    # idle counter persisted for next run
    assert cfg.state_file.exists()
    assert runner.load_idle_polls(cfg.state_file) == 0


def test_scale_up_from_existing_tfvars_current(make_config, tmp_path: Path):
    tfvars = tmp_path / "terraform" / "worker_count.auto.tfvars"
    tfvars.parent.mkdir(parents=True)
    tfvars.write_text("worker_count = 1\n")

    cfg = make_config(repo_dir=tmp_path, max_workers=5)
    api = FakeApi(pending=1, started=0)
    run_cmd = RecordingRunCmd()

    result = runner.run_once(cfg, api, run_cmd=run_cmd)

    assert result.decision.target == 2  # current(1) + pending(1)
    assert tfvars.read_text() == "worker_count = 2\n"


def test_terraform_failure_raises_runner_error(make_config, tmp_path: Path):
    cfg = make_config(repo_dir=tmp_path)
    api = FakeApi(pending=1, started=0)
    run_cmd = RecordingRunCmd(returncode=1, stderr="boom")

    with pytest.raises(RunnerError, match="boom"):
        runner.run_once(cfg, api, run_cmd=run_cmd)


# -- scale down ----------------------------------------------------------------


def test_scale_down_lands_highest_index_then_applies_then_prunes_stalled(
    make_config, tmp_path: Path
):
    tfvars = tmp_path / "terraform" / "worker_count.auto.tfvars"
    tfvars.parent.mkdir(parents=True)
    tfvars.write_text("worker_count = 2\n")

    cfg = make_config(repo_dir=tmp_path, max_workers=3, min_workers=0, scale_down_idle_polls=1)
    api = FakeApi(
        pending=0,
        started=0,
        workers=[
            Worker(name="worker-elastic-0", state="running"),
            Worker(name="worker-elastic-1", state="stalled"),
        ],
    )
    run_cmd = RecordingRunCmd()

    result = runner.run_once(cfg, api, run_cmd=run_cmd)

    assert result.decision.target == 1
    # highest-index worker landed first, before tfvars/apply
    assert api.landed == ["worker-elastic-1"]
    assert tfvars.read_text() == "worker_count = 1\n"
    # only terraform apply runs on scale-down, no ansible
    assert len(run_cmd.calls) == 1
    assert run_cmd.calls[0][0] == "terraform"
    # stalled worker pruned after apply, running one left alone
    assert api.pruned == ["worker-elastic-1"]


def test_scale_down_never_below_min_workers(make_config, tmp_path: Path):
    tfvars = tmp_path / "terraform" / "worker_count.auto.tfvars"
    tfvars.parent.mkdir(parents=True)
    tfvars.write_text("worker_count = 1\n")

    cfg = make_config(repo_dir=tmp_path, max_workers=3, min_workers=1, scale_down_idle_polls=1)
    api = FakeApi(pending=0, started=0, workers=[])
    run_cmd = RecordingRunCmd()

    result = runner.run_once(cfg, api, run_cmd=run_cmd)

    assert result.decision.target == 1  # already at min, holds
    assert result.reason == "no scaling change"
    assert run_cmd.calls == []


# -- hold / no-op --------------------------------------------------------------


def test_no_scaling_change_makes_no_subprocess_calls_but_persists_idle_state(
    make_config, tmp_path: Path
):
    tfvars = tmp_path / "terraform" / "worker_count.auto.tfvars"
    tfvars.parent.mkdir(parents=True)
    tfvars.write_text("worker_count = 2\n")

    cfg = make_config(repo_dir=tmp_path, max_workers=3, min_workers=0)
    api = FakeApi(pending=0, started=5)  # busy hold
    run_cmd = RecordingRunCmd()

    result = runner.run_once(cfg, api, run_cmd=run_cmd)

    assert result.executed is True
    assert result.decision.target == 2
    assert run_cmd.calls == []
    assert tfvars.read_text() == "worker_count = 2\n"  # untouched
    assert cfg.state_file.exists()
