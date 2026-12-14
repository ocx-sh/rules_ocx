# Copyright 2026 The OCX Authors
# SPDX-License-Identifier: Apache-2.0
"""Registry-facing rows and measures. test_measures writes `<run-dir>/measures.json`, which RESULTS.md reports."""

from __future__ import annotations

import base64
import json
import re
from pathlib import Path

from conftest import BACKEND, REGISTRY, RUN, Workspace, assert_ok, credentials, ocx, output

CONFIG = BACKEND
MEASURES = RUN / "measures.json"


def _record(key: str, value) -> None:
    data = json.loads(MEASURES.read_text()) if MEASURES.exists() else {}
    data.setdefault(BACKEND, {})[key] = value
    MEASURES.write_text(json.dumps(data, indent=2, sort_keys=True))


def _env_rows(node) -> list[dict]:
    """Every object of the manifest that carries a `key` and a `value`, wherever the report nests the environment."""
    if isinstance(node, dict):
        own = [node] if "key" in node and "value" in node else []
        return own + [r for v in node.values() for r in _env_rows(v)]
    if isinstance(node, list):
        return [r for v in node for r in _env_rows(v)]
    return []


def _files_holding(root: Path, needles: list[bytes]) -> list[str]:
    hits = []
    for p in root.rglob("*"):
        if p.is_file() and not p.is_symlink():
            try:
                data = p.read_bytes()
            except OSError:
                continue
            if any(n in data for n in needles):
                hits.append(str(p))
    return hits


def test_private_fetch_leaves_no_secret(workspace: Workspace) -> None:
    creds = credentials()
    needles = [creds["password"].encode(), base64.b64encode(f"{creds['user']}:{creds['password']}".encode())]
    c = workspace.client("a")
    res = c.run("build", "@private//:secret", config=CONFIG, lockfile="update")
    assert_ok(res, "build the private tool")
    # Control: the scan does find the token where the harness put it (the client's docker config).
    assert _files_holding(c.home, needles), "the scan cannot see the token at all"
    places = [workspace.path / "MODULE.bazel.lock", *c.external("private_linux_amd64").parent.glob("*.marker"),
              c.external("private_linux_amd64"), c.external("private"), res.exec_log]  # fmt: skip
    hits = []
    for place in places:
        hits += _files_holding(place, needles) if place.is_dir() else ([str(place)] if any(n in place.read_bytes() for n in needles) else [])
    assert hits == []


def _is_tag_lookup(row: dict) -> bool:
    return "/manifests/1.0.0" in row["uri"] or "/tags/list" in row["uri"]


def test_floating_tag_resolves_from_the_index(workspace: Workspace, log) -> None:
    index = workspace.path / "index"
    ocx(workspace.path.parent / f"{workspace.test_id}-indexhome", "--index", str(index), "index", "update", f"{REGISTRY}/rig/tool")
    (workspace.path / "BUILD.bazel").write_text((workspace.path / "BUILD.bazel").read_text() + '\nexports_files(["index"])\n')
    module = workspace.path / "MODULE.bazel"
    base = module.read_text()
    tag = f"{REGISTRY}/rig/tool:1.0.0"
    floating = f'\nocx.package(name = "floating", package = "{tag}", platforms = ["linux/amd64+libc.glibc"]{{}})\n'
    module.write_text(base + floating.format(""))
    # Controls, no index. Offline, ocx refuses the unpinned reference and names it (exit 81). Online it resolves the
    # tag from the registry, and the log shows that lookup: the witness below can see a lookup when there is one.
    offline = workspace.client("control-offline").run("query", "@@rules_ocx++ocx+floating//:all", "--repo_env=OCX_OFFLINE=1")
    assert offline.rc != 0 and "rig/tool:1.0.0" in offline.out, offline.out[-2000:]
    log.mark()
    online = workspace.client("control-online").run("query", "@@rules_ocx++ocx+floating//:all")
    assert_ok(online, "floating tag without an index, online")
    assert [r for r in log.registry() if _is_tag_lookup(r)], "control: the online resolution made no tag lookup"
    module.write_text(base + floating.format(', index = "//:index"'))
    log.mark()
    res = workspace.client("a").run("query", "@@rules_ocx++ocx+floating//:all")
    assert_ok(res, "floating tag with an index")
    assert [r["uri"] for r in log.registry() if _is_tag_lookup(r)] == []


def test_manifest_keeps_author_env_syntax_for_the_launcher(workspace: Workspace) -> None:
    # The vendor lane keeps `${installPath}` in each row's value and writes no `@VENDOR_DIR@` token: the rules never
    # read the values, the launcher renders them, and the run proves the tool starts through it.
    c = workspace.client("a")
    res = c.run("build", "//:envtpl_run", config=CONFIG)
    assert_ok(res, "envtpl_run")
    name, home, conf = output(c, "envtpl_run.txt").splitlines()
    assert name == "envtpl"
    text = (c.external("envtpl_linux_amd64") / "manifest.json").read_text()
    # The launcher expanded both rows to the vendored package directory: the tool found the file at that path.
    pkg = [p for p in json.loads(text)["vendor"]["packages"] if "/rig/envtpl:" in p["pinned_identifier"]]
    assert len(pkg) == 1, pkg
    assert home.endswith(f"/rules_ocx++ocx+envtpl_linux_amd64/{pkg[0]['content_dir']}"), home
    assert conf == "conf=conf", conf
    values = re.findall(r'"value":\s*"([^"]*)"', text)
    assert [v for v in values if "${installPath}" in v], "control: the manifest holds no templated env value at all"
    assert [v for v in values if "@VENDOR_DIR@" in v] == []
    # The two rows the package declares for the launcher (ENVTPL_HOME, ENVTPL_CONF) keep the author's syntax.
    rows = {r["key"]: r["value"] for r in _env_rows(json.loads(text)) if r.get("key", "").startswith("ENVTPL_")}
    assert rows == {"ENVTPL_HOME": "${installPath}", "ENVTPL_CONF": "${installPath}/etc/conf"}, rows


def test_set_with_no_linux_leaf_from_a_linux_client(workspace: Workspace) -> None:
    out = workspace.path / ".winonly-out"
    control = ocx(workspace.path.parent / f"{workspace.test_id}-vhome", "vendor", "-o", str(out), "-g", "winonly",
                  "-p", "linux/amd64+libc.glibc", cwd=workspace.path / "winonly", check=False)  # fmt: skip
    assert control.returncode == 78 and "winonly" in control.stderr, (control.returncode, control.stderr[-1000:])
    assert "linux/amd64" in control.stderr, "ocx vendor names the requested platform:\n" + control.stderr[-1000:]
    res = workspace.client("a").run("query", "@winonly//:all", lockfile="update")
    assert_ok(res, "winonly hub")
    assert "windows_amd64" in res.out
    assert '"project|winonly"' in (workspace.path / "MODULE.bazel.lock").read_text()


def test_client_ocx_home_is_never_used(workspace: Workspace) -> None:
    home = workspace.path.parent / f"{workspace.test_id}-clienthome"
    ocx(home, "package", "pull", "-p", "linux/amd64+libc.glibc", f"{REGISTRY}/rig/tool:1.0.0", check=True)
    tools = [p for p in (home / "home").rglob("bin/tool") if p.is_file()]
    assert tools, "no pulled tool to tamper with"
    for p in tools:
        p.chmod(0o755)
        p.write_bytes(b"#!/bin/sh\necho tampered\n")
    c = workspace.client("a")
    res = c.run("build", "//:tool_run", f"--repo_env=OCX_HOME={home / 'home'}", config=CONFIG)
    assert_ok(res, "tool_run with a tampered client home in the environment")
    assert output(c, "tool_run.txt").strip() == "tool platform=linux/amd64 libc=glibc"


def _ocx_spans(ws: Workspace, since: int) -> list[float]:
    spans, start = [], None
    for line in ws.ocx_calls()[since:]:
        kind, ts = line.split()[:2]
        if kind == "start":
            start = float(ts)
        elif start is not None:
            spans.append(float(ts) - start)
            start = None
    return spans


def test_measures(workspace: Workspace) -> None:
    c = workspace.client("a")
    # Priming fetch of a one-file set: it pays Bazel's startup, the module graph and Bazel registry files, the
    # extension's fact runs and `@ocx_tool`. None of that is the set rule's work, and none of it is in the next fetch.
    assert_ok(c.run("fetch", "--repo=@tools_linux_amd64_libc_musl"), "priming fetch of a small set")
    n = len(workspace.ocx_calls())
    small = c.run("fetch", "--repo=@tools_linux_amd64_libc_glibc")
    assert_ok(small, "fetch of a second small set")
    floor = small.seconds - sum(_ocx_spans(workspace, n))
    n = len(workspace.ocx_calls())
    fetch = c.run("fetch", "--repo=@big_linux_amd64")
    assert_ok(fetch, "fetch the 100000-file set")
    ocx_seconds = sum(_ocx_spans(workspace, n))
    files = sum(1 for p in c.external("big_linux_amd64").rglob("*") if p.is_file() or p.is_symlink())
    # The rule's own work (decode + BUILD generation + moves) is the second fetch minus its `ocx vendor` run.
    # What stays is Bazel's per-fetch cost for any set; the small set's own remainder is recorded as `floor_seconds`.
    _record("v65_big_set", {"files": files, "fetch_seconds": round(fetch.seconds, 1), "ocx_seconds": round(ocx_seconds, 1),
                            "rule_seconds": round(fetch.seconds - ocx_seconds, 1),
                            "floor_seconds": round(floor, 1)})  # fmt: skip
    batches = {}
    for kind in ("small", "big"):
        res = c.run("build", *[f"//:batch_{kind}_{i}" for i in range(5)], config=CONFIG)
        assert_ok(res, f"batch {kind}")
        batches[kind] = {"seconds": round(res.seconds, 1), "processes": res.processes()}
    _record("v31_batches", batches)
    assert files >= 100_000
