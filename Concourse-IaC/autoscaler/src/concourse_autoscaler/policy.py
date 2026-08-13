"""Pure scaling policy for the elastic worker pool.

This module has no I/O — it is the tested core of the autoscaler. Given the
current build queue / worker state it decides what the elastic worker count
*should* be, and hands back a ``Decision`` for the runner to apply and for
logging.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from concourse_autoscaler.config import Config


@dataclass(frozen=True)
class Decision:
    """The outcome of one policy evaluation.

    ``target`` — desired elastic worker count (always clamped to
    ``[cfg.min_workers, cfg.max_workers]``).
    ``reason`` — human-readable explanation, for logging.
    ``new_idle_polls`` — the idle-poll counter value to persist for the next run.
    """

    target: int
    reason: str
    new_idle_polls: int


def _clamp(value: int, cfg: "Config") -> int:
    return max(cfg.min_workers, min(value, cfg.max_workers))


def desired_elastic_workers(
    pending: int,
    started: int,
    current: int,
    idle_polls: int,
    cfg: "Config",
) -> Decision:
    """Decide the desired elastic worker count.

    Semantics (SPEC.md Contract C4):
    - ``pending > 0``: scale up to ``min(current + pending, max_workers)``;
      the static worker already provides baseline capacity, and each elastic
      worker is assumed to absorb one queued build. Idle counter resets.
    - ``pending == 0 and started == 0``: nothing queued or running, so bump
      the idle-poll counter. Once it reaches ``cfg.scale_down_idle_polls``
      consecutive idle polls, scale down by one (never below
      ``min_workers``) and reset the counter.
    - Otherwise (busy: builds running but nothing queued): hold at
      ``current`` and reset the idle counter — the fleet is doing useful
      work, not idle.
    """

    if pending > 0:
        target = _clamp(current + pending, cfg)
        return Decision(
            target=target,
            reason=(
                f"{pending} build(s) pending -> scale up to {target} "
                f"(current={current}, max={cfg.max_workers})"
            ),
            new_idle_polls=0,
        )

    if started == 0:
        new_idle_polls = idle_polls + 1
        if new_idle_polls >= cfg.scale_down_idle_polls:
            target = _clamp(current - 1, cfg)
            return Decision(
                target=target,
                reason=(
                    f"idle for {new_idle_polls} consecutive poll(s) "
                    f"(threshold={cfg.scale_down_idle_polls}) -> scale down to {target} "
                    f"(current={current}, min={cfg.min_workers})"
                ),
                new_idle_polls=0,
            )
        return Decision(
            target=_clamp(current, cfg),
            reason=(
                f"idle poll {new_idle_polls}/{cfg.scale_down_idle_polls} -> "
                f"holding at {current}"
            ),
            new_idle_polls=new_idle_polls,
        )

    # busy: builds started but nothing queued -> hold, reset idle counter
    return Decision(
        target=_clamp(current, cfg),
        reason=f"busy (started={started}, pending=0) -> holding at {current}",
        new_idle_polls=0,
    )
