# Copyright 2026 The OCX Authors
# SPDX-License-Identifier: Apache-2.0
"""Package locking (ADR 0003 § Test plan, e2e rows): a tag or index declaration records one platform manifest
digest per platform in MODULE.bazel.lock, and every set vendors `<repo>@<pin>`.

Each test publishes to a repository of its own (`lockrig.push`) and builds a minimal workspace over it
(`lockrig.workspace`), so moving a tag or deleting a manifest never touches a fixture another test reads.
Witnesses: MODULE.bazel.lock, the harness's ocx call log, nginx's `/v2/` lines, Bazel's output."""

from __future__ import annotations

import json
import shutil

import pytest
from conftest import (
    LOCK_HUB as H,
    LOCK_MUSL,
    LOCK_P as P,
    REGISTRY,
    RBE,
    ROOT,
    RUN,
    Workspace,
    _counting_wrapper,
    assert_ok,
    drop_fact,
    hub_query,
    lock_facts,
    ocx,
    ocx_work,
    pkg_decl,
    platform_slug,
    resolve_calls,
    run_hub,
    run_update,
    set_calls,
    tool_report,
    tree_bytes,
    update_client,
    ws_bytes,
)
from test_offline import offline

KEY = f"package|{H}"
SET = f"{H}_{platform_slug(P)}"


def _pin(ws, platform: str = P) -> str:
    return lock_facts(ws)[KEY]["pins"][platform]


def _tag_ws(lockrig, tag: str = "1.0", **kw):
    return lockrig.workspace(pkg_decl(H, lockrig.ident(tag)), {H: [P]}, **kw)


def test_moved_tag_keeps_the_locked_digests(lockrig, log) -> None:
    first = lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    a = ws.client("a")
    assert_ok(run_hub(a, H), "client a, first resolution")
    assert tool_report(a, H) == "tool v1"
    assert _pin(ws) == first[P]
    lockrig.push("1.0", "tool v2")
    b = ws.client("b")
    log.mark()
    assert_ok(run_hub(b, H, lockfile="error"), "client b, clean output base, tag moved, lock kept")
    assert tool_report(b, H) == "tool v1"
    uris = lockrig.uris(log)
    assert not [u for u in uris if u.endswith("/manifests/1.0")], uris  # the tag is never asked again
    assert any("/manifests/sha256:" in u for u in uris), uris  # the old digest is


def test_pinned_index_digest_vendors_the_pins(lockrig) -> None:
    leaf = lockrig.push("1.0", "tool v1")
    index = lockrig.index_digest("1.0")
    assert index != leaf[P], "control: the declared digest must be the image index, not the leaf"
    ws = lockrig.workspace(pkg_decl(H, f"{lockrig.ident('1.0')}@{index}"), {H: [P]})
    a = ws.client("a")
    assert_ok(run_hub(a, H), "client a")
    assert _pin(ws) == leaf[P]
    lockrig.delete(index)
    b = ws.client("b")
    assert_ok(run_hub(b, H, lockfile="error"), "client b, the index is gone")
    assert tool_report(b, H) == "tool v1"


def test_error_mode_moved_tag_passes_update_fails(lockrig) -> None:
    first = lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    assert_ok(hub_query(ws.client("a"), H), "client a, first resolution")
    switch = f"--repo_env=RULES_OCX_UPDATE={H}"
    control = hub_query(ws.client("control"), H, switch, lockfile="error")
    assert_ok(control, "switch run before the tag moved: unchanged digests pass")
    lockrig.push("1.0", "tool v2")
    assert_ok(hub_query(ws.client("b"), H, lockfile="error"), "error mode, tag moved: the fact answers")
    res = hub_query(ws.client("c"), H, switch, lockfile="error")
    assert res.rc != 0 and "facts" in res.out, "the switch run must fail with Bazel's text about the changed facts:\n" + res.out[-2000:]
    assert _pin(ws) == first[P], "error mode must not write the lock"


def test_fresh_home_tag_resolves(lockrig) -> None:
    first = lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    assert_ok(hub_query(ws.client("a"), H), "a tag on a fresh OCX_HOME")
    calls = resolve_calls(ws)
    assert calls and all("--remote" in c for c in calls), calls
    assert _pin(ws) == first[P]


def test_tag_lock_vendors_the_platform_digest(lockrig) -> None:
    first = lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    a = ws.client("a")
    assert_ok(run_hub(a, H), "client a")
    vendored = f"{REGISTRY}/{lockrig.repo}@{first[P]}"
    mine = [c for c in set_calls(ws) if vendored in c]
    assert mine and all(f"-p {P}" in c and "--remote" not in c for c in mine), set_calls(ws)
    manifest = json.loads((a.external(SET) / "manifest.json").read_text(encoding="utf-8"))
    assert (manifest["platform"]["os"], manifest["platform"]["architecture"]) == ("linux", "amd64")
    assert [p["digest"] for p in manifest["packages"]] == [first[P]]
    lockrig.push("1.0", "tool v2")
    b = ws.client("b")
    assert_ok(run_hub(b, H, lockfile="error"), "client b, tag moved: the root-digest check still passes")
    assert tool_report(b, H) == "tool v1"


def test_platform_outside_the_index_is_refused(lockrig) -> None:
    arm = "linux/arm64+libc.glibc"
    lockrig.push("1.0", "tool v1")
    ws = lockrig.workspace(pkg_decl(H, lockrig.ident("1.0"), platforms=(P, arm)), {H: [P, arm]})
    res = hub_query(ws.client("a"), H)
    # `ocx package vendor -p` for a platform without a build exits 79, as install and pull do. Its own stderr names the
    # platform and lists the offered ones; the failure text names it in its first line and in the argv.
    assert res.rc != 0 and "(exit 79)" in res.out, res.out[-2000:]
    head, _, rest = res.out.partition("(exit 79): ocx ")
    assert f"for '{arm}' failed" in head.splitlines()[-1], res.out[-2000:]
    argv_line, _, after = rest.partition("\n")
    assert f"-p {arm}" in argv_line, argv_line
    assert f"no build for {arm}; available platforms: " in after.partition("\nhint:")[0], res.out[-2000:]
    assert set_calls(ws) == [], "no set was fetched"
    calls = resolve_calls(ws)
    assert len(calls) == 2, "the first platform resolves, the second is refused by ocx, and nothing follows: " + repr(calls)
    assert f"-p {P}" in calls[0] and f"-p {arm}" in calls[1], calls


def test_full_vendor_refusal_is_not_hinted_as_gone(lockrig) -> None:
    # The content holds a `bin/ghost` link that resolves to nothing: `--manifest-only` writes no files and cannot tell,
    # a full vendor refuses it (exit 65).
    lockrig.push("1.0", "tool v1", dangling="ghost")
    ws = _tag_ws(lockrig)
    res = ws.client("a").run("fetch", f"--repo=@{SET}", lockfile="update")
    assert res.rc != 0 and "(exit 65)" in res.out and "ghost" in res.out, res.out[-2000:]
    assert KEY in lock_facts(ws), "the extension's fact is written"
    assert "may be gone from the registry" not in res.out, res.out[-2000:]


def test_snapshot_refresh_invalidates_the_fact(lockrig) -> None:
    first = lockrig.push("1.0", "tool v1")
    ws = lockrig.workspace(pkg_decl(H, lockrig.ident("1.0"), index='"//:index"'), {H: [P]}, index=True)
    assert_ok(hub_query(ws.client("a"), H), "client a")
    assert _pin(ws) == first[P]
    n = len(ws.ocx_calls())
    assert_ok(hub_query(ws.client("hit"), H), "client hit, snapshot unchanged")
    assert resolve_calls(ws, n) == [], "control: an unchanged snapshot keeps the fact"
    second = lockrig.push("1.0", "tool v2")
    lockrig.refresh_index(ws)
    assert_ok(hub_query(ws.client("b"), H), "client b, snapshot refreshed")
    assert resolve_calls(ws, n), "a refreshed snapshot must resolve again"
    assert _pin(ws) == second[P] != first[P]


@pytest.mark.parametrize("hubs", [(H,), (H, "lk2")], ids=["one-declaration", "two-declarations"])
def test_clean_checkout_without_the_derived_catalog_matches_the_lock(lockrig, hubs) -> None:
    """ocx completes a published snapshot's derived catalog (`<registry>/c/index.json`) during a resolve, so the fact
    records the snapshot after the last resolve: a checkout without the catalog resolves, completes it and matches the lock.
    Declarations that share the snapshot behave like one: they take one watched walk of the directory and record one state.

    The snapshot is the committed `examples/package/index` (ocx.sh), which holds one package: every declaration names it.
    A registry the rig pushes to is derived and gets no catalog."""
    plat = "linux/amd64"
    decls = "".join(pkg_decl(hub, "ocx.sh/jqlang/jq:latest", (plat,), index='"//:index"') for hub in hubs)
    ws = lockrig.workspace(decls, {hub: [plat] for hub in hubs})
    shutil.copytree(ROOT / "examples" / "package" / "index", ws.path / "index", ignore=shutil.ignore_patterns("c"))
    with (ws.path / "BUILD.bazel").open("a") as build:
        build.write('exports_files(["index"])\n')
    assert_ok(hub_query(ws.client("a"), H), "first resolution")
    n = len(ws.ocx_calls())
    assert_ok(hub_query(ws.client("b"), H), "second run, the snapshot holds its catalog")
    assert resolve_calls(ws, n) == [], "every fact records the snapshot with its catalog"
    catalogs = list((ws.path / "index").glob("*/c/index.json"))
    assert len(catalogs) == 1, "control: a resolve writes the catalog"
    lock = (ws.path / "MODULE.bazel.lock").read_bytes()
    shutil.rmtree(catalogs[0].parent)
    n = len(ws.ocx_calls())
    assert_ok(hub_query(ws.client("clean"), H, lockfile="error"), "clean checkout, error mode")
    assert len(resolve_calls(ws, n)) == len(hubs), "control: the checkout without the catalog costs one resolve per declaration"
    assert catalogs[0].is_file(), "the resolve completes the snapshot"
    assert (ws.path / "MODULE.bazel.lock").read_bytes() == lock


def test_set_fetch_leaves_the_snapshot_unchanged(lockrig) -> None:
    lockrig.push("1.0", "tool v1")
    ws = lockrig.workspace(pkg_decl(H, lockrig.ident("1.0"), index='"//:index"'), {H: [P]}, index=True)
    before = tree_bytes(ws.path / "index")
    a = ws.client("a")
    assert_ok(hub_query(a, H), "resolve")
    assert_ok(a.run("fetch", f"--repo=@{SET}", lockfile="update"), "set fetch")
    assert tree_bytes(ws.path / "index") == before
    # Without the tag's row the snapshot cannot answer: a frozen resolve fails, it does not ask the registry.
    root = ws.path / "index"
    rows = [f for f in root.rglob("*.json") if f.relative_to(root).as_posix().endswith(f"/p/{lockrig.repo}.json")]
    assert len(rows) == 1, rows
    rows[0].unlink()
    res = hub_query(ws.client("b"), H)
    assert res.rc != 0 and "has no entry for" in res.out and f"run bazel run @{H}//:update" in res.out, res.out[-2000:]


def test_offline_fresh_tag_names_the_fix(lockrig) -> None:
    lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    host = ws.client("host")
    assert_ok(host.run("build", "--nobuild", f"//:run_{H}", lockfile="update"), "modules and the first resolution, online")
    drop_fact(ws, KEY)  # the lock keeps its registry file hashes: the network-less client reads those files from the repository cache
    res = offline(ws.client("offline"), host, f"//:run_{H}")
    out = res.stdout + res.stderr
    assert res.returncode != 0 and "bcr.bazel.build" not in out, out[-2000:]
    assert f"hint: MODULE.bazel.lock holds no digests for '{H}'; resolve the tag once online" in out, out[-2000:]


@pytest.mark.parametrize(("fault", "text"), [
    ("two_roots", f"rules_ocx: '{H}': ocx package vendor reported 2 roots; a package needs exactly one"),
    ("index_digest", f"rules_ocx: the tag of '{H}' moved while it was resolved; run the update again"),
], ids=["two-roots", "two-indexes"])  # fmt: skip
def test_vendor_shape_errors(lockrig, fault: str, text: str) -> None:
    lockrig.push("1.0", "tool v1", platforms=(P, LOCK_MUSL))
    ws = lockrig.workspace(pkg_decl(H, lockrig.ident("1.0"), platforms=(P, LOCK_MUSL)), {H: [P, LOCK_MUSL]}, fault=fault)
    res = hub_query(ws.client("a"), H)
    assert res.rc != 0 and text in res.out, res.out[-2000:]
    if fault == "index_digest":
        assert len(resolve_calls(ws)) == 4, "the check resolves the whole declaration once more, then fails"


def test_gone_platform_manifest_names_the_update(lockrig) -> None:
    leaf = lockrig.push("1.0", "tool v1")
    index = lockrig.index_digest("1.0")
    ws = _tag_ws(lockrig)
    assert_ok(hub_query(ws.client("a"), H), "client a")
    lockrig.delete(index, leaf[P])
    res = ws.client("b").run("fetch", f"--repo=@{SET}", lockfile="error")
    assert res.rc != 0, res.out[-2000:]
    hint = f"hint: the platform manifest MODULE.bazel.lock pins for '{H}' may be gone from the registry; run bazel mod deps --lockfile_mode=update --repo_env=RULES_OCX_UPDATE={H}"
    assert hint in res.out, res.out[-2000:]


def test_result_lines(lockrig) -> None:
    first = lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    a = ws.client("a")
    first_run = hub_query(a, H)
    assert_ok(first_run, "first resolution")
    assert "->" not in first_run.out and "unchanged" not in first_run.out, "a first resolve replaces nothing"
    same = hub_query(a, H, f"--repo_env=RULES_OCX_UPDATE={H}")
    assert_ok(same, "switch, tag unmoved")
    assert f"rules_ocx: {H}: unchanged" in same.out, same.out[-2000:]
    second = lockrig.push("1.0", "tool v2")
    moved = hub_query(a, H, f"--repo_env=RULES_OCX_UPDATE={H},{H}")
    assert_ok(moved, "switch, tag moved")
    assert f"rules_ocx: {H} {P}: {first[P]} -> {second[P]}" in moved.out, moved.out[-2000:]


def test_refresh_and_off_modes(lockrig) -> None:
    lockrig.push("1.0", "tool v1", platforms=(P, LOCK_MUSL))
    ws = lockrig.workspace(pkg_decl(H, lockrig.ident("1.0"), platforms=(P, LOCK_MUSL)), {H: [P, LOCK_MUSL]})
    assert_ok(hub_query(ws.client("a"), H), "client a")
    lock_text = (ws.path / "MODULE.bazel.lock").read_text(encoding="utf-8")
    n = len(ws.ocx_calls())
    assert_ok(hub_query(ws.client("refresh"), H, lockfile="refresh"), "refresh")
    assert resolve_calls(ws, n) == [], "refresh uses the stored fact"
    n = len(ws.ocx_calls())
    assert_ok(hub_query(ws.client("off"), H, lockfile="off"), "off")
    assert len(resolve_calls(ws, n)) == 2, "off resolves once per platform"
    assert (ws.path / "MODULE.bazel.lock").read_text(encoding="utf-8") == lock_text, "off writes nothing"


def test_switch_naming_a_project_does_not_resolve(lockrig) -> None:
    ws, _, _ = _project_and_tag(lockrig)
    assert_ok(hub_query(ws.client("a"), "proj"), "client a, both declarations")
    n = len(ws.ocx_calls())
    assert_ok(hub_query(ws.client("b"), "proj", "--repo_env=RULES_OCX_UPDATE=proj"), "switch naming the project")
    assert resolve_calls(ws, n) == [], "an unchanged project resolves nothing"
    n = len(ws.ocx_calls())
    assert_ok(hub_query(ws.client("c"), "proj", "--repo_env=RULES_OCX_UPDATE=proj,tg"), "switch naming the tag too")
    calls = resolve_calls(ws, n)
    assert calls and not [c for c in calls if "--project" in c], "control: the tag resolves, the project does not:\n" + "\n".join(calls)


def test_switch_leaves_no_trace_in_the_lock(lockrig) -> None:
    lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    res = hub_query(ws.client("a"), H, f"--repo_env=RULES_OCX_UPDATE={H}")
    assert_ok(res, "switch run")
    assert f"rules_ocx: RULES_OCX_UPDATE={H} is set;" in res.out, res.out[-2000:]
    assert "RULES_OCX_UPDATE" not in (ws.path / "MODULE.bazel.lock").read_text(encoding="utf-8")


def test_hub_tool_finds_its_record(lockrig) -> None:
    lockrig.push("1.0", "tool v1")
    ws = _tag_ws(lockrig)
    a = ws.client("a")
    assert_ok(run_hub(a, H), "the hub's tool through its launcher")
    assert tool_report(a, H) == "tool v1"


# ---- The `update` targets (ADR 0003 § The `update` targets): a pre-configured `ocx`, for a project or an index only.

HB = "lb"


def _pin_of(ws, hub: str, platform: str = P) -> str:
    return lock_facts(ws)[f"package|{hub}"]["pins"][platform]


def _project_toml(lockrig, repo: str | None = None) -> str:
    return f'[tools]\ntool = "@REGISTRY@/{repo or lockrig.repo}:1.0"\n'


def _project_decl(hub: str = "proj") -> str:
    return (f'ocx.project(name = "{hub}", groups = ["default"], ocx_lock = "//:ocx.lock", ocx_toml = "//:ocx.toml", '
            f'platforms = ["{P}"])\n')  # fmt: skip


def _project_ws(lockrig, *, dir_name: str | None = None):
    """Only a project declaration, over this test's repository, resolved once."""
    lockrig.push("1.0", "tool v1")
    ws = lockrig.workspace(_project_decl(), {"proj": [P]}, toml=_project_toml(lockrig), dir_name=dir_name)
    assert_ok(hub_query(ws.client("a"), "proj"), "first resolution of the project")
    return ws


def _project_and_tag(lockrig, *, dir_name: str | None = None):
    """A project over a second repository and a tag over the first, both resolved once; returns (workspace, project repository, its leaf)."""
    repo_b = lockrig.repo + "-b"
    lockrig.push("1.0", "a v1")
    leaf_b = lockrig.push("1.0", "b v1", repo=repo_b)
    decls = _project_decl() + pkg_decl("tg", lockrig.ident("1.0"))
    ws = lockrig.workspace(decls, {"proj": [P], "tg": [P]}, toml=_project_toml(lockrig, repo_b), dir_name=dir_name)
    assert_ok(hub_query(ws.client("a"), "proj"), "first resolution of both declarations")
    return ws, repo_b, leaf_b


def _settle(client, target: str) -> None:
    """Builds the update target once, so that `MODULE.bazel.lock` is what this client writes before a byte comparison."""
    assert_ok(client.run("build", target, "--spawn_strategy=local", lockfile="update"), f"build {target}")


def _project_fact(ws) -> dict:
    return lock_facts(ws)["project|proj"]


def test_project_update_moves_the_lock_and_the_next_command_moves_the_fact(lockrig) -> None:
    ws = _project_ws(lockrig)
    u = update_client(ws, "u")
    _settle(u, "@proj//:update")
    before, fact = ws_bytes(ws), _project_fact(ws)
    lockrig.push("1.0", "tool v2")
    assert_ok(run_update(u, "@proj//:update"), "bazel run @proj//:update")
    after = ws_bytes(ws)
    changed = {k for k in before.keys() | after.keys() if before.get(k) != after.get(k)}
    assert changed == {"ocx.lock"}, changed  # the update runs no Bazel: MODULE.bazel.lock is still the old one
    assert _project_fact(ws) == fact
    assert_ok(hub_query(ws.client("next"), "proj"), "the next plain Bazel command")
    assert _project_fact(ws) != fact, "the extension watches ocx.lock: its fact moves without RULES_OCX_UPDATE"


def test_project_update_appends_user_arguments_after_the_baked_ones(lockrig) -> None:
    ws = _project_ws(lockrig)
    u = update_client(ws, "u")
    _settle(u, "@proj//:update")
    before, n = ws_bytes(ws), len(ws.ocx_calls())
    for group in ("a b", "a)b", "x=1"):
        res = run_update(u, "@proj//:update", "-g", group)
        assert res.rc == 64 and f"unknown group '{group}'" in res.out, (group, res.rc, res.out[-1500:])
    assert ws_bytes(ws) == before, "a refused update writes nothing"


def test_project_update_in_a_workspace_path_with_a_space(lockrig) -> None:
    ws = _project_ws(lockrig, dir_name="a workspace")
    assert " " in str(ws.path)
    old_lock = (ws.path / "ocx.lock").read_bytes()
    lockrig.push("1.0", "tool v2")
    assert_ok(run_update(update_client(ws, "u"), "@proj//:update"), "bazel run @proj//:update in a path with a space")
    assert (ws.path / "ocx.lock").read_bytes() != old_lock


def test_index_update_moves_the_snapshot_and_the_next_command_moves_the_fact(lockrig) -> None:
    first = lockrig.push("1.0", "tool v1")
    ws = lockrig.workspace(pkg_decl(H, lockrig.ident("1.0"), index='"//:index"'), {H: [P]}, index=True)
    assert_ok(hub_query(ws.client("a"), H), "first resolution")
    assert _pin(ws) == first[P]
    u = update_client(ws, "u")
    _settle(u, f"@{H}//:update")
    snapshot = tree_bytes(ws.path / "index")
    second = lockrig.push("1.0", "tool v2")
    assert_ok(run_update(u, f"@{H}//:update"), f"bazel run @{H}//:update")
    assert tree_bytes(ws.path / "index") != snapshot, "ocx refreshed the snapshot"
    assert _pin(ws) == first[P], "the update runs no Bazel: the fact is still the old one"
    assert_ok(hub_query(ws.client("next"), H), "the next plain Bazel command")
    assert _pin(ws) == second[P] != first[P], "the extension watches the snapshot: its fact moves"


def test_tag_and_pinned_declarations_have_no_update_target(lockrig) -> None:
    lockrig.push("1.0", "tool v1")
    pinned = f"{lockrig.ident('1.0')}@{lockrig.index_digest('1.0')}"
    ws = lockrig.workspace(pkg_decl(H, lockrig.ident("1.0")) + pkg_decl("lp", pinned), {H: [P], "lp": [P]})
    assert_ok(hub_query(ws.client("a"), H), "first resolution")
    for hub in (H, "lp"):
        res = ws.client(f"q-{hub}").run("query", f"@{hub}//:update", lockfile="update")
        assert res.rc != 0 and "not declared in package" in res.out, (hub, res.rc, res.out[-1500:])


def test_dependency_snapshot_has_no_update_target(lockrig) -> None:
    lockrig.push("1.0", "tool v1")
    test_id = lockrig.id + "-dep"
    ws_dir = RUN / "ws" / test_id
    shutil.rmtree(ws_dir, ignore_errors=True)
    (ws_dir / "dep").mkdir(parents=True)
    (ws_dir / "MODULE.bazel").write_text(
        'module(name = "index_root")\nbazel_dep(name = "dep", version = "0.0.0")\nbazel_dep(name = "platforms", version = "1.0.0")\n'
        'local_path_override(module_name = "dep", path = "dep")\n'
        f'bazel_dep(name = "rules_ocx", version = "0.0.0")\nlocal_path_override(module_name = "rules_ocx", path = "{ROOT}")\n'
    )  # fmt: skip
    (ws_dir / "BUILD.bazel").write_text("")
    shutil.copytree(RBE / "workspace" / "platforms", ws_dir / "platforms")
    (ws_dir / ".bazelversion").write_text((ROOT / ".bazelversion").read_text())
    (ws_dir / "dep" / "MODULE.bazel").write_text(
        'module(name = "dep", version = "0.0.0")\nbazel_dep(name = "rules_ocx", version = "0.0.0")\n'
        'ocx = use_extension("@rules_ocx//ocx:extensions.bzl", "ocx")\n'
        + pkg_decl("dep_tool", lockrig.ident("1.0"), index='"//:index"') + 'use_repo(ocx, "dep_tool")\n'
    )  # fmt: skip
    (ws_dir / "dep" / "BUILD.bazel").write_text('exports_files(["index"])\n')
    ocx(ws_dir.parent / f"{test_id}-indexhome", "--index", str(ws_dir / "dep" / "index"), "index", "update", lockrig.ident("1.0"))
    counter = ws_dir / ".ocx-calls.log"
    ws = Workspace(ws_dir, test_id, counter, _counting_wrapper(ws_dir.parent / f"{test_id}-ocx", counter))
    lockrig.workspaces.append(ws)
    assert_ok(hub_query(ws.client("a"), "dep_tool"), "first resolution")
    snapshot, n = tree_bytes(ws_dir / "dep" / "index"), len(ws.ocx_calls())
    res = ws.client("q").run("query", "@@rules_ocx++ocx+dep_tool//:update", lockfile="update")
    assert res.rc != 0 and "not declared in package" in res.out, res.out[-1500:]
    assert tree_bytes(ws_dir / "dep" / "index") == snapshot
    assert not (ws_dir / "index").exists(), "nothing is written into this workspace"
    assert ocx_work(ws, n) == []
