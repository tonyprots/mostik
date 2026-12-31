"""«Ничего не отправлять» (`sendNothing` в settings.json): агентам — отказ, облаку — тоже."""

from __future__ import annotations

import io
import json

import pytest

from mostik_engine import cli, mcp, paths, privacy


def switch(on: object) -> None:
    paths.mostik_home().mkdir(parents=True, exist_ok=True)
    (paths.mostik_home() / "settings.json").write_text(json.dumps({"sendNothing": on}), encoding="utf-8")


def run(*argv: str) -> tuple[int, dict]:
    out = io.StringIO()
    code = cli.main(list(argv), io.StringIO(""), out)
    return code, json.loads(out.getvalue())


def call(method: str, params: dict | None = None) -> dict:
    return mcp.handle({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})


def test_cli_refuses_everything_but_spec():
    assert run("meetings", "list")[0] == 0
    switch(True)
    code, out = run("meetings", "list")
    assert code == 1 and out["error"]["code"] == "nothing_leaves"
    assert run("spec")[0] == 0
    switch(False)
    assert run("meetings", "list")[0] == 0


def test_mcp_gives_no_data():
    switch(True)
    assert "result" in call("initialize") and call("tools/list")["result"]["tools"]
    refused = call("tools/call", {"name": "meetings_list", "arguments": {}})["result"]
    assert refused["isError"] and privacy.AGENTS_PAUSED in refused["content"][0]["text"]
    for method in ("resources/list", "resources/read", "prompts/get"):
        assert "error" in call(method, {"uri": "mostik://meetings", "name": "x"}), method


def test_hook_is_silent(monkeypatch):
    monkeypatch.setattr(cli.api, "session_context", lambda cwd: {"text": "встреча"})
    out = io.StringIO()
    cli.hook_session_start(io.StringIO("{}"), out)
    assert out.getvalue()
    switch(True)
    out = io.StringIO()
    assert cli.hook_session_start(io.StringIO("{}"), out) == 0
    assert out.getvalue() == ""


def test_cloud_is_refused_even_with_consent():
    command = {"cmd": "polish", "backend": "claude", "consent": True}
    assert privacy.refusal(command) is None
    switch(True)
    assert privacy.refusal(command) == privacy.NOTHING_LEAVES
    assert privacy.refusal({"cmd": "polish", "backend": "local"}) is None


@pytest.mark.parametrize("value", ["true", 1, None])
def test_only_a_real_true_counts(value):
    switch(value)
    assert not privacy.nothing_leaves()
