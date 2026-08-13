from __future__ import annotations

import pytest

from concourse_autoscaler.__main__ import build_arg_parser


def test_once_is_required():
    parser = build_arg_parser()
    with pytest.raises(SystemExit):
        parser.parse_args([])


def test_once_flag_parses():
    parser = build_arg_parser()
    args = parser.parse_args(["--once"])
    assert args.once is True
    assert args.dry_run is False
    assert args.verbose is False


def test_dry_run_and_verbose_flags_parse():
    parser = build_arg_parser()
    args = parser.parse_args(["--once", "--dry-run", "--verbose"])
    assert args.dry_run is True
    assert args.verbose is True
