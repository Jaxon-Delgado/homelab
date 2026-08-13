"""CLI entry point: config -> api -> policy -> runner."""

from __future__ import annotations

import argparse
import logging
import subprocess
import sys
from dataclasses import replace

from concourse_autoscaler.concourse_api import AutoscalerError, ConcourseApi
from concourse_autoscaler.config import Config, ConfigError
from concourse_autoscaler.runner import RunnerError, run_once

logger = logging.getLogger("concourse_autoscaler")


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="concourse-autoscaler",
        description=(
            "Poll Concourse build queue/worker state and scale the elastic "
            "worker pool via Terraform + Ansible."
        ),
    )
    parser.add_argument(
        "--once",
        action="store_true",
        required=True,
        help="run a single poll-and-scale cycle and exit (the only supported mode today)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="log intended actions without writing files or running terraform/ansible "
        "(overrides AUTOSCALER_DRY_RUN)",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="enable debug logging",
    )
    return parser


def _configure_logging(verbose: bool) -> None:
    logging.basicConfig(
        stream=sys.stdout,
        level=logging.DEBUG if verbose else logging.INFO,
        format="%(asctime)s %(levelname)-8s %(name)s: %(message)s",
    )


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    _configure_logging(args.verbose)

    try:
        cfg = Config.from_env()
    except ConfigError as exc:
        logger.error("configuration error: %s", exc)
        return 2

    if args.dry_run and not cfg.dry_run:
        cfg = replace(cfg, dry_run=True)

    logger.debug(
        "config: url=%s user=%s repo_dir=%s max=%d min=%d idle_polls_threshold=%d "
        "state_file=%s dry_run=%s",
        cfg.concourse_url,
        cfg.concourse_username,
        cfg.repo_dir,
        cfg.max_workers,
        cfg.min_workers,
        cfg.scale_down_idle_polls,
        cfg.state_file,
        cfg.dry_run,
    )

    api = ConcourseApi(cfg.concourse_url, cfg.concourse_username, cfg.concourse_password)
    try:
        result = run_once(cfg, api, run_cmd=subprocess.run)
    except AutoscalerError as exc:
        logger.error("Concourse API error: %s", exc)
        return 1
    except RunnerError as exc:
        logger.error("runner error: %s", exc)
        return 1
    finally:
        api.close()

    if result.decision is not None:
        logger.info(
            "run complete: target=%d (%s)", result.decision.target, result.reason
        )
    else:
        logger.info("run complete: %s", result.reason)

    return 0


if __name__ == "__main__":
    sys.exit(main())
