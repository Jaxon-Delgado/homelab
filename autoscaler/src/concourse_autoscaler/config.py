"""Environment-driven configuration for the autoscaler.

All configuration comes from environment variables (see SPEC.md Contract C4).
``Config.from_env`` validates everything up front and raises ``ConfigError``
(a ``ValueError`` subclass) with a message that names the offending variable,
so a bad deploy fails loudly instead of misbehaving at 3am.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping

_TRUE_VALUES = {"1", "true", "yes", "on"}
_FALSE_VALUES = {"0", "false", "no", "off"}


class ConfigError(ValueError):
    """Raised when required autoscaler configuration is missing or invalid."""


@dataclass(frozen=True)
class Config:
    concourse_url: str
    concourse_username: str
    concourse_password: str
    repo_dir: Path
    max_workers: int
    min_workers: int
    scale_down_idle_polls: int
    state_file: Path
    dry_run: bool

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None) -> "Config":
        env = os.environ if env is None else env

        concourse_url = _require_str(env, "CONCOURSE_URL").rstrip("/")
        concourse_username = _require_str(env, "CONCOURSE_USERNAME")
        concourse_password = _require_str(env, "CONCOURSE_PASSWORD")
        repo_dir = Path(_require_str(env, "AUTOSCALER_REPO_DIR")).expanduser()

        max_workers = _parse_int(env, "AUTOSCALER_MAX_WORKERS", default=3)
        min_workers = _parse_int(env, "AUTOSCALER_MIN_WORKERS", default=0)
        scale_down_idle_polls = _parse_int(
            env, "AUTOSCALER_SCALE_DOWN_IDLE_POLLS", default=5
        )

        if min_workers < 0:
            raise ConfigError("AUTOSCALER_MIN_WORKERS must be >= 0")
        if max_workers < min_workers:
            raise ConfigError(
                f"AUTOSCALER_MAX_WORKERS ({max_workers}) must be >= "
                f"AUTOSCALER_MIN_WORKERS ({min_workers})"
            )
        if scale_down_idle_polls < 1:
            raise ConfigError("AUTOSCALER_SCALE_DOWN_IDLE_POLLS must be >= 1")

        state_file_raw = (env.get("AUTOSCALER_STATE_FILE") or "").strip()
        state_file = (
            Path(state_file_raw).expanduser()
            if state_file_raw
            else repo_dir / ".autoscaler-state.json"
        )

        dry_run = _parse_bool(env, "AUTOSCALER_DRY_RUN", default=False)

        return cls(
            concourse_url=concourse_url,
            concourse_username=concourse_username,
            concourse_password=concourse_password,
            repo_dir=repo_dir,
            max_workers=max_workers,
            min_workers=min_workers,
            scale_down_idle_polls=scale_down_idle_polls,
            state_file=state_file,
            dry_run=dry_run,
        )


def _require_str(env: Mapping[str, str], key: str) -> str:
    value = (env.get(key) or "").strip()
    if not value:
        raise ConfigError(f"{key} is required but was not set")
    return value


def _parse_int(env: Mapping[str, str], key: str, *, default: int) -> int:
    raw = env.get(key)
    if raw is None or raw.strip() == "":
        return default
    try:
        return int(raw.strip())
    except ValueError as exc:
        raise ConfigError(f"{key} must be an integer, got {raw!r}") from exc


def _parse_bool(env: Mapping[str, str], key: str, *, default: bool) -> bool:
    raw = env.get(key)
    if raw is None or raw.strip() == "":
        return default
    normalized = raw.strip().lower()
    if normalized in _TRUE_VALUES:
        return True
    if normalized in _FALSE_VALUES:
        return False
    raise ConfigError(
        f"{key} must be a boolean-like value ({sorted(_TRUE_VALUES | _FALSE_VALUES)}), "
        f"got {raw!r}"
    )
