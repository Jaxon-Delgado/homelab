from __future__ import annotations

from concourse_autoscaler.policy import desired_elastic_workers


def test_scale_up_from_zero(make_config):
    cfg = make_config(max_workers=3, min_workers=0)
    decision = desired_elastic_workers(pending=1, started=0, current=0, idle_polls=0, cfg=cfg)
    assert decision.target == 1
    assert decision.new_idle_polls == 0


def test_scale_up_adds_current_plus_pending(make_config):
    cfg = make_config(max_workers=5, min_workers=0)
    decision = desired_elastic_workers(pending=2, started=0, current=1, idle_polls=3, cfg=cfg)
    assert decision.target == 3
    assert decision.new_idle_polls == 0


def test_scale_up_clamps_at_max(make_config):
    cfg = make_config(max_workers=3, min_workers=0)
    decision = desired_elastic_workers(pending=10, started=0, current=1, idle_polls=0, cfg=cfg)
    assert decision.target == 3


def test_scale_up_resets_idle_counter_even_when_started_gt_zero(make_config):
    cfg = make_config(max_workers=3, min_workers=0)
    decision = desired_elastic_workers(pending=1, started=2, current=1, idle_polls=4, cfg=cfg)
    assert decision.target == 2
    assert decision.new_idle_polls == 0


def test_idle_counter_increments_below_threshold(make_config):
    cfg = make_config(max_workers=3, min_workers=0, scale_down_idle_polls=5)
    decision = desired_elastic_workers(pending=0, started=0, current=2, idle_polls=1, cfg=cfg)
    assert decision.target == 2  # holding, no scale-down yet
    assert decision.new_idle_polls == 2


def test_idle_counter_starts_from_zero(make_config):
    cfg = make_config(max_workers=3, min_workers=0, scale_down_idle_polls=5)
    decision = desired_elastic_workers(pending=0, started=0, current=2, idle_polls=0, cfg=cfg)
    assert decision.target == 2
    assert decision.new_idle_polls == 1


def test_scale_down_triggers_exactly_at_threshold(make_config):
    cfg = make_config(max_workers=3, min_workers=0, scale_down_idle_polls=5)
    # idle_polls=4 -> new count 5 == threshold -> scale down fires
    decision = desired_elastic_workers(pending=0, started=0, current=3, idle_polls=4, cfg=cfg)
    assert decision.target == 2
    assert decision.new_idle_polls == 0
    assert "scale down" in decision.reason


def test_scale_down_does_not_fire_one_poll_early(make_config):
    cfg = make_config(max_workers=3, min_workers=0, scale_down_idle_polls=5)
    # idle_polls=3 -> new count 4 < threshold 5 -> hold
    decision = desired_elastic_workers(pending=0, started=0, current=3, idle_polls=3, cfg=cfg)
    assert decision.target == 3
    assert decision.new_idle_polls == 4


def test_scale_down_never_drops_below_min_workers(make_config):
    cfg = make_config(max_workers=3, min_workers=1, scale_down_idle_polls=1)
    decision = desired_elastic_workers(pending=0, started=0, current=1, idle_polls=1, cfg=cfg)
    assert decision.target == 1  # max(1 - 1, 1) == 1
    assert decision.new_idle_polls == 0


def test_scale_down_from_min_workers_zero_stays_at_zero(make_config):
    cfg = make_config(max_workers=3, min_workers=0, scale_down_idle_polls=1)
    decision = desired_elastic_workers(pending=0, started=0, current=0, idle_polls=1, cfg=cfg)
    assert decision.target == 0
    assert decision.new_idle_polls == 0


def test_busy_holds_current_and_resets_idle_counter(make_config):
    cfg = make_config(max_workers=3, min_workers=0, scale_down_idle_polls=5)
    decision = desired_elastic_workers(pending=0, started=3, current=2, idle_polls=4, cfg=cfg)
    assert decision.target == 2
    assert decision.new_idle_polls == 0
    assert "busy" in decision.reason


def test_busy_with_zero_current_holds_at_zero(make_config):
    cfg = make_config(max_workers=3, min_workers=0)
    decision = desired_elastic_workers(pending=0, started=1, current=0, idle_polls=0, cfg=cfg)
    assert decision.target == 0
    assert decision.new_idle_polls == 0


def test_never_exceeds_max_workers_even_from_high_current(make_config):
    cfg = make_config(max_workers=2, min_workers=0)
    decision = desired_elastic_workers(pending=5, started=0, current=2, idle_polls=0, cfg=cfg)
    assert decision.target == 2


def test_never_below_min_workers_when_current_already_at_min(make_config):
    cfg = make_config(max_workers=3, min_workers=2, scale_down_idle_polls=2)
    decision = desired_elastic_workers(pending=0, started=0, current=2, idle_polls=1, cfg=cfg)
    assert decision.target == 2
    assert decision.new_idle_polls == 0
