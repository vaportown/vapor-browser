#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""
Zero-dependency trace validator for vapor-browser's `BrowserSession.tla` specification.

Reads complete, uncoalesced BrowserSessionLedger exports from the first event.
Checks the following projections of BrowserSession.tla. Supply one --expected-steps
per file from the producer to also detect a missing suffix:
  - TypeOK
  - ProfileIsolation
  - MonotonicEpoch
  - NoStaleRefAction
  - ClosedTabImmutable

Usage:
  python3 specs/validate_trace.py path/to/trace.jsonl
  python3 specs/validate_trace.py --self-test
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable

VALID_EVENTS = frozenset(
    {
        "open_tab",
        "navigate",
        "snapshot",
        "action_ok",
        "action_rejected_stale",
        "action_rejected_closed",
        "close_tab",
    }
)


class TraceViolation(Exception):
    """Raised when a trace step violates the TLA+ spec or a safety invariant."""

    def __init__(self, step: Any, invariant: str, detail: str) -> None:
        self.step = step
        self.invariant = invariant
        self.detail = detail
        super().__init__(f"step {step}: invariant {invariant} violated: {detail}")


@dataclass
class ValidatorState:
    last_step: int = 0
    open_tabs: dict[str, str] = field(default_factory=dict)
    tab_epoch: dict[str, int] = field(default_factory=dict)
    tab_refs: dict[str, frozenset[str]] = field(default_factory=dict)
    closed_tabs: set[str] = field(default_factory=set)
    seen_profiles: dict[str, str] = field(default_factory=dict)


def _is_nonneg_int(val: Any) -> bool:
    return isinstance(val, int) and not isinstance(val, bool) and 0 <= val < 2**64


def _is_nonempty_str(val: Any) -> bool:
    return isinstance(val, str) and len(val) > 0


def _check_post_invariants(state: ValidatorState, step: int) -> None:
    overlap = set(state.open_tabs.keys()) & state.closed_tabs
    if overlap:
        raise TraceViolation(
            step,
            "ProfileIsolation",
            f"open_tabs and closed_tabs overlap: {sorted(overlap)}",
        )
    for tab in state.closed_tabs:
        if state.tab_refs.get(tab, frozenset()):
            raise TraceViolation(
                step,
                "ClosedTabImmutable",
                f"closed tab {tab!r} still has active refs",
            )


def validate_step(state: ValidatorState, event: dict[str, Any], line_no: int) -> None:
    if not isinstance(event, dict):
        raise TraceViolation(line_no, "TypeOK", "event must be a JSON object")

    step = event.get("step")
    if not _is_nonneg_int(step):
        raise TraceViolation(line_no, "TypeOK", "step must be a UInt64")
    if step != state.last_step + 1:
        raise TraceViolation(step, "CompleteTrace", f"expected step {state.last_step + 1}")

    kind = event.get("event")
    if not isinstance(kind, str) or kind not in VALID_EVENTS:
        raise TraceViolation(step, "TypeOK", f"unknown event type {kind!r}")
    tab, profile, epoch = event.get("tab"), event.get("profile"), event.get("epoch")
    if not _is_nonempty_str(tab) or not _is_nonempty_str(profile) or not _is_nonneg_int(epoch):
        raise TraceViolation(step, "TypeOK", "expected tab, profile and observed UInt64 epoch")

    if kind == "open_tab":
        if tab in state.closed_tabs:
            raise TraceViolation(step, "ClosedTabImmutable", f"cannot reopen closed tab {tab!r}")
        if tab in state.open_tabs:
            raise TraceViolation(step, "ProfileIsolation", f"tab {tab!r} is already open")
        if epoch != 0:
            raise TraceViolation(step, "MonotonicEpoch", f"new tab {tab!r} must start at epoch 0")
        state.open_tabs[tab] = profile
        state.seen_profiles[tab] = profile
        state.tab_epoch[tab] = epoch
        state.tab_refs[tab] = frozenset()
    else:
        if tab not in state.seen_profiles:
            raise TraceViolation(step, "CompleteTrace", f"no open event for {tab!r}")
        if state.seen_profiles[tab] != profile:
            raise TraceViolation(step, "ProfileIsolation", f"profile changed for tab {tab!r}")

        closed = tab in state.closed_tabs
        if closed and kind not in ("action_rejected_closed", "action_rejected_stale"):
            raise TraceViolation(step, "ClosedTabImmutable", f"{kind} on closed tab {tab!r}")
        advances = kind in ("navigate", "snapshot")
        target = state.tab_epoch[tab] + int(advances)
        if epoch != target:
            raise TraceViolation(
                step, "MonotonicEpoch", f"{kind} on {tab!r} reported epoch {epoch}, expected {target}"
            )
        if advances:
            refs = event.get("refs") if kind == "snapshot" else []
            if not isinstance(refs, list) or not all(_is_nonempty_str(r) for r in refs):
                raise TraceViolation(step, "TypeOK", "snapshot requires a list of refs")
            state.tab_epoch[tab] = epoch
            state.tab_refs[tab] = frozenset(refs)
        elif kind == "close_tab":
            del state.open_tabs[tab]
            state.closed_tabs.add(tab)
            state.tab_refs[tab] = frozenset()
        else:
            ref, expected = event.get("ref"), event.get("expected_epoch")
            if not _is_nonempty_str(ref) or not _is_nonneg_int(expected):
                raise TraceViolation(step, "TypeOK", f"{kind} requires a ref and expected_epoch")
            reason = event.get("reason")
            if closed:
                # Swift emits action_rejected_stale with reason tab_closed.
                # The model has a distinct rejected_closed outcome.
                if reason != "tab_closed" and not (kind == "action_rejected_closed" and reason is None):
                    raise TraceViolation(step, "ClosedTabImmutable", "wrong rejection for closed tab")
            elif kind == "action_rejected_closed" or reason == "tab_closed":
                raise TraceViolation(step, "ClosedTabImmutable", "closed rejection on an open tab")
            else:
                rejection = None
                if expected != epoch:
                    rejection = "stale_epoch"
                elif ref not in state.tab_refs[tab]:
                    rejection = "unknown_ref"
                outcome = "action_rejected_stale" if rejection else "action_ok"
                if kind != outcome or reason != rejection:
                    raise TraceViolation(
                        step, "NoStaleRefAction", f"expected {outcome} ({rejection}) for {ref!r}"
                    )

    state.last_step = step
    _check_post_invariants(state, step)


def validate_events(events: Iterable[dict[str, Any]], expected_steps: int | None = None) -> int:
    state = ValidatorState()
    for idx, event in enumerate(events, start=1):
        validate_step(state, event, idx)
    if state.last_step == 0:
        raise TraceViolation(0, "CompleteTrace", "empty trace")
    if expected_steps is not None and state.last_step != expected_steps:
        raise TraceViolation(state.last_step, "CompleteTrace", f"expected {expected_steps} events")
    return state.last_step


def validate_file(path: Path, expected_steps: int | None = None) -> int:
    events: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8") as fh:
        for line_no, raw in enumerate(fh, start=1):
            stripped = raw.strip()
            if not stripped:
                continue
            try:
                obj = json.loads(stripped)
            except json.JSONDecodeError as exc:
                raise TraceViolation(line_no, "TypeOK", f"invalid JSON: {exc}") from exc
            events.append(obj)
    return validate_events(events, expected_steps)


def _run_self_test() -> None:
    # A complete BrowserSessionLedger trace, including both reasons a live tab
    # can reject a ref, and Swift's tab_closed encoding on a historical tab.
    def row(step, kind, epoch, **fields):
        return dict(step=step, event=kind, tab="t1", profile="work", epoch=epoch) | fields

    events = [
        row(1, "open_tab", 0),
        dict(row(2, "open_tab", 0), tab="t2", profile="personal"),
        row(3, "navigate", 1),
        row(4, "snapshot", 2, refs=["@e1", "@e2"]),
        row(5, "action_ok", 2, ref="@e1", expected_epoch=2),
        row(6, "action_rejected_stale", 2, ref="@e1", expected_epoch=1, reason="stale_epoch"),
        row(7, "action_rejected_stale", 2, ref="@e9", expected_epoch=2, reason="unknown_ref"),
        row(8, "navigate", 3),
        row(9, "action_rejected_stale", 3, ref="@e1", expected_epoch=3, reason="unknown_ref"),
        dict(row(10, "snapshot", 1, refs=["@e1"]), tab="t2", profile="personal"),
        dict(row(11, "action_ok", 1, ref="@e1", expected_epoch=1), tab="t2", profile="personal"),
        row(12, "close_tab", 3),
        row(13, "action_rejected_stale", 3, ref="@e1", expected_epoch=3, reason="tab_closed"),
        row(14, "action_rejected_closed", 3, ref="@e1", expected_epoch=3),
    ]
    count = validate_events(events, len(events))
    try:
        validate_events(events[:-1], len(events))
    except TraceViolation as exc:
        if exc.invariant != "CompleteTrace":
            raise
    else:
        raise AssertionError("truncated suffix accepted")

    def change(n, **patch):
        return events[: n - 1] + [dict(events[n - 1], **patch)]

    cases = [
        ("empty", "CompleteTrace", []),
        ("missing first event", "CompleteTrace", events[1:]),
        ("missing middle event", "CompleteTrace", events[:4] + events[5:]),
        ("duplicate step", "CompleteTrace", change(5, step=4)),
        ("missing step", "TypeOK", [{k: v for k, v in events[0].items() if k != "step"}]),
        ("missing observed epoch", "TypeOK", change(5, epoch=None)),
        ("missing profile", "TypeOK", change(5, profile=None)),
        ("boolean epoch", "TypeOK", change(3, epoch=True)),
        ("unknown event kind", "TypeOK", change(5, event=[])),
        ("profile mutation", "ProfileIsolation", change(3, profile="personal")),
        ("rebind", "ProfileIsolation", change(2, tab="t1")),
        ("rejected under another profile", "ProfileIsolation", change(6, profile="personal")),
        ("nonzero initial epoch", "MonotonicEpoch", change(1, epoch=1)),
        ("jump on navigate", "MonotonicEpoch", change(3, epoch=2)),
        ("regress on navigate", "MonotonicEpoch", change(8, epoch=1)),
        ("same snapshot epoch", "MonotonicEpoch", change(4, epoch=1)),
        ("jump on snapshot", "MonotonicEpoch", change(4, epoch=3)),
        ("stale epoch accepted", "NoStaleRefAction", change(5, expected_epoch=1)),
        ("wrong observed epoch", "MonotonicEpoch", change(5, epoch=3)),
        ("unknown ref accepted", "NoStaleRefAction", change(5, ref="@e9")),
        ("fresh ref rejected", "NoStaleRefAction", change(6, expected_epoch=2)),
        ("wrong stale reason", "NoStaleRefAction", change(6, reason="unknown_ref")),
        ("reject closed on open tab", "ClosedTabImmutable", change(6, event="action_rejected_closed")),
        ("wrong rejected epoch", "MonotonicEpoch", change(7, epoch=1)),
        ("wrong close epoch", "MonotonicEpoch", change(12, epoch=4)),
        ("wrong closed ref epoch", "MonotonicEpoch", change(13, epoch=1)),
        ("wrong closed reason", "ClosedTabImmutable", change(13, reason="stale_epoch")),
        ("acting on closed tab", "ClosedTabImmutable", change(13, event="action_ok")),
        ("navigate closed tab", "ClosedTabImmutable", change(13, event="navigate", epoch=4)),
        ("reopen closed tab", "ClosedTabImmutable", change(13, event="open_tab", epoch=0)),
    ]
    for name, expected_inv, trace in cases:
        try:
            validate_events(trace)
        except TraceViolation as exc:
            if exc.invariant != expected_inv:
                raise AssertionError(
                    f"case '{name}': expected {expected_inv}, got {exc.invariant}: {exc}"
                ) from exc
        else:
            raise AssertionError(f"case '{name}': expected {expected_inv} violation, but trace passed")

    print(f"self-test passed: {count} steps and {len(cases)} injected violations verified.")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate vapor-browser JSONL traces against BrowserSession.tla."
    )
    parser.add_argument("traces", nargs="*", type=Path, help="Path(s) to JSONL trace file(s)")
    parser.add_argument("--self-test", action="store_true", help="Run built-in positive/negative self-tests")
    parser.add_argument("--expected-steps", action="append", type=int, help="producer event count, once per trace")
    args = parser.parse_args(argv)

    if args.self_test:
        _run_self_test()
        return 0

    if not args.traces:
        parser.error("provide a trace path or pass --self-test")

    counts = args.expected_steps or [None] * len(args.traces)
    if len(counts) != len(args.traces):
        parser.error("supply one --expected-steps per trace")
    for trace, expected in zip(args.traces, counts):
        try:
            count = validate_file(trace, expected)
        except TraceViolation as exc:
            print(f"TRACE VIOLATION ({trace}): {exc}", file=sys.stderr)
            return 1
        print(f"OK: validated {count} trace steps in {trace}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
