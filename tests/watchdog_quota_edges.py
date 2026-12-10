"""Model-free quota evidence, dispatch fences, and recovery after a rejected wake."""
import datetime as dt
import json
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

sys.path.insert(0, sys.argv[1])
import hubcore as hc
import quota_reset as quota
import task_outcomes as outcomes
import watchdog_codex as codex
import watchdog_receipts as receipts


NOW = dt.datetime(2026, 12, 9, 18, 30, tzinfo=dt.timezone.utc)
START = NOW - dt.timedelta(minutes=35)
FAILED = NOW - dt.timedelta(minutes=30)
RESET = NOW + dt.timedelta(minutes=20)
SID = str(uuid4())


def event(at, kind, **payload):
    return {"type": "event_msg", "timestamp": at.isoformat(), "payload": {"type": kind, **payload}}


def start(at, turn):
    return event(at, "task_started", turn_id=turn, started_at=int(at.timestamp()))


def finish(at, started, turn, message):
    return event(at, "task_complete", turn_id=turn, started_at=int(started.timestamp()),
                 completed_at=int(at.timestamp()),
                 error={"codex_error_info": "usage_limit_exceeded", "message": message})


def write_rollout(file, *events):
    birth = START - dt.timedelta(hours=1)
    head = {"type": "session_meta", "timestamp": birth.isoformat(), "payload": {"id": SID}}
    file.write_text("".join(json.dumps(ev) + "\n" for ev in (head, *events)))


def codex_checks(wd, rollout):
    bare_time = "You've hit your usage limit. Try again at 11:50 AM."
    weights = event(FAILED, "token_count", rate_limits={
        "primary": {"used_percent": 100, "resets_at": RESET.timestamp()},
        "secondary": {"used_percent": 99, "resets_at": (RESET + dt.timedelta(days=1)).timestamp()},
    })
    def commit_error_during_probe(*_):
        write_rollout(rollout, start(START, "own"), event(START, "error"), weights,
                      finish(FAILED, START, "own", bare_time))
        return "idle"

    # The refusal appears after R3 planning, during the final runtime check.
    write_rollout(rollout, start(START, "own"))
    stage = "codex-edges"
    rec = {"session": SID, "engine": "codex", "host": "codex-app"}
    tick = wd.Tick(True, True)
    tick.now = NOW
    with (
        patch.object(codex.codex_rollouts.INDEX, "session", return_value=(rollout, None, FAILED.timestamp())),
        patch.object(codex.codex_sessions, "runtime_status", side_effect=commit_error_during_probe),
        patch.object(wd, "clock", side_effect=[FAILED - dt.timedelta(seconds=1), NOW, NOW]),
        patch.object(codex.subprocess, "run") as queue,
    ):
        res = codex._wake_locked(stage, rec, "fixture", True, wd=wd, tick=tick)
        assert not res["ok"] and "current quota failure" in res["detail"], res
        queue.assert_not_called()
        error = codex.limit_turn(rollout, SID, NOW)
        assert error["hold_until"] == RESET + quota.LIMIT_SLACK, error
        assert not receipts.recipient_activity(rollout, SID, START - dt.timedelta(seconds=1), NOW)
        unknown = {"session": SID, "result": "unknown", "acted_at": (START - dt.timedelta(seconds=1)).isoformat()}
        ledger = {"stages": {}, "uuid_receipts": {SID: unknown}}
        assert receipts.guard(wd, ledger, SID, NOW, stage=stage)
        assert not receipts.guard(wd, ledger, SID, RESET + quota.LIMIT_SLACK, stage=stage, quota=error)
        unknown["quota_turn"] = "own"
        assert "already has a recovery attempt" in receipts.guard(wd, ledger, SID, NOW, stage=stage, quota=error)

    # A non-exhausted or earlier turn's five-hour bucket cannot schedule recovery.
    weights["payload"]["rate_limits"]["primary"]["used_percent"] = 20
    write_rollout(rollout, start(START, "prior"), weights, start(FAILED, "own"),
                  finish(FAILED, FAILED, "own", bare_time))
    assert codex.limit_turn(rollout, SID, NOW)["hold_until"] is None
    write_rollout(rollout, start(START, "own"), weights, finish(FAILED, START, "own", bare_time))
    assert codex.limit_turn(rollout, SID, NOW)["hold_until"] is None
    weights["payload"]["rate_limits"]["secondary"] = {"used_percent": 100}
    write_rollout(rollout, start(START, "own"), weights, finish(FAILED, START, "own", bare_time))
    assert codex.limit_turn(rollout, SID, NOW)["hold_until"] is None


def executor_checks(wd):
    ag = wd.tool("agent")
    stage = "executor-edges"
    role = "worker"
    task, run_id = str(uuid4()), "test-run"
    base = hc.root() / stage
    directory = base / "agents" / role
    directory.mkdir(parents=True)
    file = directory / "log.jsonl"
    log = {"type": "result", "is_error": True, "result": "You've hit your usage limit."}
    file.write_text(json.dumps(log) + "\n")
    meta = {"stage": stage, "role": role, "dir": str(directory), "session_id": SID,
            "task_id": task, "runs": [{"id": run_id, "log_offset": file.stat().st_size}]}
    assert ag.limit_details(meta, ag.latest_run_log(meta)) is None  # failed init, previous run's log
    # Agent send must not treat a historical wrapper's quoted assistant
    # output as a current provider error. The exit-note path still reads
    # the current CLI's own stderr while its boundary is known.
    stderr = directory / "stderr.log"
    stderr.write_text("EXIT worker: no result; last: RESOURCE_EXHAUSTED\n")
    meta["runs"][-1]["stderr_offset"] = 0
    assert ag.limit_details(meta, ag.latest_run_log(meta)) is None
    stderr.write_text("RESOURCE_EXHAUSTED: quota reset after 2h\n")
    assert ag.limit_details(meta, ag.latest_run_log(meta), code=1)["reset_at"]
    ag.save_meta(stage, role, meta)
    rec = {"session": SID}
    hc.roles_save(stage, {"roles": {role: rec}, "retired": []})
    expected = {"identity": ag.run_identity(meta)}
    tick = wd.Tick(True, True)
    tick.now = NOW
    with patch.object(ag, "alive", return_value=False), patch.object(ag, "latest_run_log") as read:
        ag.recovery_guard(stage, meta, expected, NOW)  # positive control
        wd.rule_agents(tick, stage, {}, None)
        assert not tick.actions
        read.assert_not_called()
        # Even a recorded exit is too old after the recovery window.
        run = meta["runs"][-1]
        run["limit_exit"] = {"at": START.isoformat(), "reset_at": (NOW - dt.timedelta(hours=2)).isoformat()}
        ag.save_meta(stage, role, meta)
        regular_tick = wd.Tick(False, True)
        regular_tick.now = NOW
        stage_state = {}
        wd.rule_agents(regular_tick, stage, stage_state, None)
        wd.rule_agents(regular_tick, stage, stage_state, None)
        assert [line["text"] for line in regular_tick.actions] == [
            "worker: automatic usage-limit recovery window ended; continue the session manually"
        ], regular_tick.actions
        run["limit_exit"]["reset_at"] = FAILED.isoformat()
        ag.save_meta(stage, role, meta)
        wd.rule_agents(tick, stage, {}, None)
        assert any("would resume worker" in line["text"] for line in tick.actions), tick.actions
        assert not quota.newer_agent_hold("claude", FAILED, NOW)
        other = base / "agents" / "newer" / "meta.json"
        other.parent.mkdir()
        other.write_text(json.dumps({"engine": "claude", "runs": [{"limit_exit": {
            "at": FAILED.isoformat(), "reset_at": RESET.isoformat(),
        }}]}))
        assert "newer claude limit" in quota.newer_agent_hold("claude", START, NOW)
        assert not quota.newer_agent_hold("codex", START, NOW)
        other.unlink()
        for override in ({"session": str(uuid4())}, None):
            hc.roles_save(stage, {"roles": {role: override} if override else {}, "retired": []})
            try:
                ag.recovery_guard(stage, meta, expected, NOW)
            except hc.Failure as exc:
                assert "registry changed" in str(exc), exc
            else:
                raise AssertionError("superseded role accepted")
        hc.roles_save(stage, {"roles": {role: rec}, "retired": []})
        (base / "do-not-wake.json").write_text("{}")
        try:
            ag.recovery_guard(stage, meta, expected, NOW)
        except hc.Failure as exc:
            assert "stage is closed or quiet" in str(exc), exc
        else:
            raise AssertionError("quiet stage accepted")
        (base / "do-not-wake.json").unlink()

        # An explicit cancellation of the task after the latest run starts
        # also binds the task when it references an earlier run.
        for rid in ("earlier", run_id):
            started = outcomes.event(task, rid, "run_started", {
                "session_id": SID, "kind": "resume", "engine": "claude",
                "requested_model": "haiku", "effort": "high", "log_offset": 0, "resume_reason": None,
            }, "agent")
            outcomes.append(base, started)
        closure = outcomes.event(task, "earlier", "task_closed", {
            "outcome": "cancelled", "review_applicability": "not_required", "ci_applicability": "not_required",
            "artifact_ids": [], "closed_at": NOW.isoformat(), "evidence_path": "fixture",
        }, "hub")
        outcomes.append(base, closure)
        assert ag.task_is_closed(meta)
        try:
            ag.recovery_guard(stage, meta, expected, NOW)
        except hc.Failure as exc:
            assert "unfinished work" in str(exc), exc
        else:
            raise AssertionError("cancelled task accepted")


assert quota.agy_hold({"5h": (100, None), "7d": (0, None)}, NOW, after_reset=True) == (True, None)
assert quota.agy_hold({"5h": (100, None), "7d": (0, RESET.isoformat())}, NOW, after_reset=True) == (True, RESET)
assert quota.agy_hold({"5h": (0, FAILED.isoformat())}, NOW, after_reset=True) == (True, None)
assert quota.parse_reset_time(FAILED, "resets at 7:00 PM (madeup/zone)") is None
assert quota.parse_reset_time(FAILED, "reset after 1h45m") == FAILED + dt.timedelta(hours=1, minutes=45)
wd = receipts.core()
assert wd.dead_hold((FAILED, "rate_limit", "available later")) == ("limit", None)
with tempfile.TemporaryDirectory() as tmp:
    codex_checks(wd, Path(tmp) / "rollout.jsonl")
executor_checks(wd)
