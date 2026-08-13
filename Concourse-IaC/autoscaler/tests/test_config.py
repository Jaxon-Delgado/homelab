from __future__ import annotations

from pathlib import Path

import pytest

from concourse_autoscaler.config import Config, ConfigError

REQUIRED_ENV = {
    "CONCOURSE_URL": "http://concourse.test:8080/",
    "CONCOURSE_USERNAME": "admin",
    "CONCOURSE_PASSWORD": "hunter2",
    "AUTOSCALER_REPO_DIR": "/opt/concourse-deploy",
}


def test_defaults_applied_when_optional_vars_absent():
    cfg = Config.from_env(dict(REQUIRED_ENV))
    assert cfg.concourse_url == "http://concourse.test:8080"  # trailing slash stripped
    assert cfg.concourse_username == "admin"
    assert cfg.concourse_password == "hunter2"
    assert cfg.repo_dir == Path("/opt/concourse-deploy")
    assert cfg.max_workers == 3
    assert cfg.min_workers == 0
    assert cfg.scale_down_idle_polls == 5
    assert cfg.state_file == Path("/opt/concourse-deploy/.autoscaler-state.json")
    assert cfg.dry_run is False


@pytest.mark.parametrize("missing_key", list(REQUIRED_ENV.keys()))
def test_missing_required_var_raises_config_error(missing_key):
    env = dict(REQUIRED_ENV)
    del env[missing_key]
    with pytest.raises(ConfigError, match=missing_key):
        Config.from_env(env)


def test_blank_required_var_raises_config_error():
    env = dict(REQUIRED_ENV)
    env["CONCOURSE_USERNAME"] = "   "
    with pytest.raises(ConfigError, match="CONCOURSE_USERNAME"):
        Config.from_env(env)


@pytest.mark.parametrize(
    "key", ["AUTOSCALER_MAX_WORKERS", "AUTOSCALER_MIN_WORKERS", "AUTOSCALER_SCALE_DOWN_IDLE_POLLS"]
)
def test_bad_int_raises_config_error(key):
    env = dict(REQUIRED_ENV)
    env[key] = "not-a-number"
    with pytest.raises(ConfigError, match=key):
        Config.from_env(env)


def test_max_workers_below_min_workers_raises():
    env = dict(REQUIRED_ENV)
    env["AUTOSCALER_MAX_WORKERS"] = "1"
    env["AUTOSCALER_MIN_WORKERS"] = "2"
    with pytest.raises(ConfigError, match="AUTOSCALER_MAX_WORKERS"):
        Config.from_env(env)


def test_negative_min_workers_raises():
    env = dict(REQUIRED_ENV)
    env["AUTOSCALER_MIN_WORKERS"] = "-1"
    with pytest.raises(ConfigError, match="AUTOSCALER_MIN_WORKERS"):
        Config.from_env(env)


def test_scale_down_idle_polls_must_be_at_least_one():
    env = dict(REQUIRED_ENV)
    env["AUTOSCALER_SCALE_DOWN_IDLE_POLLS"] = "0"
    with pytest.raises(ConfigError, match="AUTOSCALER_SCALE_DOWN_IDLE_POLLS"):
        Config.from_env(env)


def test_explicit_state_file_overrides_default():
    env = dict(REQUIRED_ENV)
    env["AUTOSCALER_STATE_FILE"] = "/var/lib/autoscaler/state.json"
    cfg = Config.from_env(env)
    assert cfg.state_file == Path("/var/lib/autoscaler/state.json")


@pytest.mark.parametrize(
    "raw,expected",
    [
        ("true", True),
        ("True", True),
        ("1", True),
        ("yes", True),
        ("on", True),
        ("false", False),
        ("0", False),
        ("no", False),
        ("off", False),
    ],
)
def test_dry_run_boolean_parsing(raw, expected):
    env = dict(REQUIRED_ENV)
    env["AUTOSCALER_DRY_RUN"] = raw
    cfg = Config.from_env(env)
    assert cfg.dry_run is expected


def test_dry_run_bad_value_raises():
    env = dict(REQUIRED_ENV)
    env["AUTOSCALER_DRY_RUN"] = "maybe"
    with pytest.raises(ConfigError, match="AUTOSCALER_DRY_RUN"):
        Config.from_env(env)


def test_config_is_frozen():
    cfg = Config.from_env(dict(REQUIRED_ENV))
    with pytest.raises(Exception):
        cfg.max_workers = 99  # type: ignore[misc]
