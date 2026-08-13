from __future__ import annotations

from pathlib import Path

import pytest

from concourse_autoscaler.config import Config


@pytest.fixture
def make_config(tmp_path: Path):
    """Factory for a Config pointed at a scratch repo dir, with overridable fields."""

    def _make(**overrides) -> Config:
        repo_dir = overrides.pop("repo_dir", tmp_path)
        defaults = dict(
            concourse_url="http://concourse.test",
            concourse_username="admin",
            concourse_password="hunter2",
            repo_dir=repo_dir,
            max_workers=3,
            min_workers=0,
            scale_down_idle_polls=5,
            state_file=repo_dir / ".autoscaler-state.json",
            dry_run=False,
        )
        defaults.update(overrides)
        return Config(**defaults)

    return _make
