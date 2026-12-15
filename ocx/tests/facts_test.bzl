# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Unit tests for ocx/private/facts.bzl."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//ocx/private:facts.bzl", "declaration_kind", "fact_decode", "fact_hit", "fact_key", "fact_value", "manifest_env", "pinned_identifier", "resolve_args", "result_lines", "root_digest", "same_index_check", "snapshot_inputs", "update_names", "update_warning")
load("//ocx/private:set_repo.bzl", "vendor_args")

def _tag(**kwargs):
    base = dict(kind = "project", name = "tools", lock = "abc", identifier = "", index = "", groups = [], bindings = [], platforms = [], snapshot_files = None)
    base.update(kwargs)
    return struct(**base)

_TOOLS = {"linux/amd64": [["cmake", "binary"]]}

def _value(tag, **kwargs):
    # A value of the tag's own kind; a project value holds no pins.
    args = dict(kind = tag.kind, tools = _TOOLS, pins = {} if tag.kind == "project" else {p: "sha256:" + "1" * 64 for p in tag.platforms})
    args.update(kwargs)
    return fact_value(tag, **args)

def _key_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, fact_key(_tag()) != fact_key(_tag(kind = "tag", identifier = "ocx.sh/x:1")))
    asserts.true(env, fact_key(_tag()) != fact_key(_tag(name = "other")))
    asserts.equals(env, fact_key(_tag()), fact_key(_tag()))
    asserts.equals(env, "project|tools", fact_key(_tag()))
    asserts.equals(env, "package|tools", fact_key(_tag(kind = "tag", identifier = "ocx.sh/x:1@sha256:aa")))
    asserts.equals(env, fact_key(_tag(lock = "abc")), fact_key(_tag(lock = "abd")), "a lock edit stays on the same key and misses on the value")
    return unittest.end(env)

def _hit_test_impl(ctx):
    env = unittest.begin(ctx)
    stored = _value(_tag())
    asserts.true(env, fact_hit(_tag(), stored))
    asserts.false(env, fact_hit(_tag(), None))
    return unittest.end(env)

def _miss_test_impl(ctx):
    env = unittest.begin(ctx)
    stored = _value(_tag())
    for change in [
        {"lock": "def"},
        {"groups": ["g"]},
        {"bindings": ["cmake"]},
        {"platforms": ["linux/amd64"]},
        {"name": "other"},
        {"kind": "tag"},
        {"identifier": "ocx.sh/x:1"},
    ]:
        asserts.false(env, fact_hit(_tag(**change), stored), "a changed {} must miss".format(change.keys()))
    return unittest.end(env)

def _populated_test_impl(ctx):
    env = unittest.begin(ctx)
    tag = _tag(groups = ["a", "b"], bindings = ["cmake", "ninja"], platforms = ["linux/amd64", "darwin/arm64"])
    stored = _value(tag)
    asserts.true(env, fact_hit(tag, stored), "control: the same populated tag hits")
    for change in [
        {"groups": ["b", "a"]},
        {"groups": ["a"]},
        {"bindings": ["ninja", "cmake"]},
        {"platforms": ["darwin/arm64", "linux/amd64"]},
        {"platforms": ["linux/amd64"]},
    ]:
        asserts.false(env, fact_hit(_tag(**dict({"groups": ["a", "b"], "bindings": ["cmake", "ninja"], "platforms": ["linux/amd64", "darwin/arm64"]}, **change)), stored), "a changed {} must miss".format(change.keys()))
    return unittest.end(env)

def _stored_shape_test_impl(ctx):
    env = unittest.begin(ctx)
    good = json.decode(_value(_tag()))
    asserts.true(env, fact_hit(_tag(), json.encode(good)), "control: an intact value hits")
    for field in ["tools", "platforms", "lock", "pins", "kind"]:
        broken = {k: v for k, v in good.items() if k != field}
        asserts.false(env, fact_hit(_tag(), json.encode(broken)), "a value without `{}` must miss".format(field))
    return unittest.end(env)

def _manifest_env_test_impl(ctx):
    env = unittest.begin(ctx)
    plain = manifest_env("/h", "", False, False, False)
    asserts.equals(env, "/h", plain["OCX_HOME"])
    asserts.equals(env, "1", plain["OCX_NO_PROJECT"], "a pinned row")
    asserts.equals(env, "0", plain["OCX_NO_VERIFY"], "the explicit policy rows are always written")
    asserts.equals(env, "0", plain["OCX_ALLOW_YANKED"])
    asserts.false(env, "OCX_CONFIG" in plain, "no ambient or site row is read or forwarded")
    asserts.false(env, "OCX_NO_CONFIG" in plain)

    full = manifest_env("/h", "/c.toml", True, True, True)
    asserts.equals(env, "/c.toml", full["OCX_CONFIG"])
    asserts.equals(env, "1", full["OCX_NO_CONFIG"])
    asserts.equals(env, "1", full["OCX_NO_VERIFY"])
    asserts.equals(env, "1", full["OCX_ALLOW_YANKED"])
    return unittest.end(env)

def _decode_test_impl(ctx):
    env = unittest.begin(ctx)
    decoded = fact_decode(_value(_tag()))
    asserts.false(env, "available_platforms" in decoded, "a fact records no available platforms")
    asserts.equals(env, _TOOLS, decoded["tools"])
    asserts.equals(env, None, fact_decode("not json"))
    asserts.equals(env, None, fact_decode("[1]"), "not an object")
    asserts.equals(env, None, fact_decode("{\"v\":"), "a truncated object")
    asserts.false(env, fact_hit(_tag(), "{\"v\":"), "a truncated fact is a miss")
    asserts.equals(env, None, fact_decode(None), "not a string")
    asserts.equals(env, None, fact_decode("{\"v\": 2}"), "an unknown version")
    asserts.equals(env, None, fact_decode("{\"v\": 1}"), "a missing field")
    asserts.false(env, fact_hit(_tag(), "{\"v\": 2}"), "an unknown version is a miss")
    asserts.false(env, fact_hit(_tag(), "garbage"), "an unreadable value is a miss")
    return unittest.end(env)

def _update_names_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], update_names(None))
    asserts.equals(env, [], update_names(""))
    asserts.equals(env, ["jq"], update_names("jq"))
    asserts.equals(env, ["jq", "cmake"], update_names(" jq, cmake ,,"))
    return unittest.end(env)

key_test = unittest.make(_key_test_impl)
hit_test = unittest.make(_hit_test_impl)
miss_test = unittest.make(_miss_test_impl)
populated_test = unittest.make(_populated_test_impl)
stored_shape_test = unittest.make(_stored_shape_test_impl)
manifest_env_test = unittest.make(_manifest_env_test_impl)
decode_test = unittest.make(_decode_test_impl)
update_names_test = unittest.make(_update_names_test_impl)

# ---- Declaration kinds and facts. ----

_D1 = "sha256:" + "1" * 64
_D2 = "sha256:" + "2" * 64
_PLATS = ["linux/amd64+libc.glibc", "linux/arm64+libc.glibc"]

def _decl_tag(**kwargs):
    # `kind` is the declaration kind; `snapshot_files` is what snapshot_inputs() read, None for the other kinds.
    base = dict(kind = "tag", name = "jq", lock = "", identifier = "ghcr.io/acme/jq:1.8", index = "", groups = [], bindings = [], platforms = _PLATS, snapshot_files = None)
    base.update(kwargs)
    return struct(**base)

def _decl_tools(name = "jq"):
    return {p: [[name, "binary"]] for p in _PLATS}

_PINS = {_PLATS[0]: _D1, _PLATS[1]: _D2}

def _decl_value(tag = None, **kwargs):
    tag = tag or _decl_tag()
    args = dict(kind = tag.kind, tools = _decl_tools(), pins = _PINS)
    args.update(kwargs)
    return fact_value(tag, **args)

def _declaration_kind_test_impl(ctx):
    env = unittest.begin(ctx)
    pinned = "ghcr.io/acme/jq:1.8@sha256:" + "a" * 64
    asserts.equals(env, "project", declaration_kind(struct(kind = "project", name = "t", identifier = "", index = "")).kind)
    asserts.equals(env, "pinned", declaration_kind(struct(kind = "package", name = "jq", identifier = pinned, index = "")).kind)
    asserts.equals(env, "pinned", declaration_kind(struct(kind = "package", name = "jq", identifier = pinned, index = "//:snap")).kind, "an index on a pinned declaration is routing, not the lock")
    asserts.equals(env, "index", declaration_kind(struct(kind = "package", name = "jq", identifier = "ghcr.io/acme/jq:1.8", index = "//:snap")).kind)
    asserts.equals(env, "tag", declaration_kind(struct(kind = "package", name = "jq", identifier = "ghcr.io/acme/jq:1.8", index = "")).kind)
    asserts.equals(env, "tag", declaration_kind(struct(kind = "package", name = "jq", identifier = "ghcr.io/acme/jq@sha256:" + "A" * 64, index = "")).kind, "an uppercase digest is no digest")
    asserts.equals(env, "", declaration_kind(struct(kind = "package", name = "jq", identifier = "ghcr.io/acme/jq:1.8", index = "")).error)
    bad = declaration_kind(struct(kind = "package", name = "jq", identifier = "-x", index = ""))
    asserts.equals(env, "rules_ocx: 'jq': the identifier '-x' must start with a letter or digit", bad.error, "identifier-start error")
    return unittest.end(env)

def _declaration_key_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "package|jq", fact_key(_decl_tag()))
    asserts.equals(env, "package|jq", fact_key(_decl_tag(identifier = "ghcr.io/acme/jq:1.9")), "the key does not hold the identifier")
    asserts.equals(env, "package|jq", fact_key(_decl_tag(kind = "pinned")))
    asserts.equals(env, "package|jq", fact_key(_decl_tag(kind = "index")))
    asserts.equals(env, "project|dev_tools", fact_key(_decl_tag(kind = "project", name = "dev_tools", lock = "abc")), "the key does not hold the lock")
    return unittest.end(env)

def _foreign_value_misses_test_impl(ctx):
    env = unittest.begin(ctx)
    tag = _decl_tag()
    value = json.decode(_decl_value())
    asserts.true(env, fact_hit(tag, _decl_value()), "a value of the same inputs is a hit")
    other = json.encode(dict(value, v = 2))
    asserts.false(env, fact_hit(tag, other), "another version of the same inputs is a miss")
    asserts.equals(env, None, fact_decode(other), "and does not decode")
    for label, tools in [
        ("a non-list platform entry", {p: 5 for p in _PLATS}),
        ("a row that is not a pair", {p: [["jq"]] for p in _PLATS}),
        ("a row of non-strings", {p: [[1, 2]] for p in _PLATS}),
        ("a bare string row", {p: ["jq"] for p in _PLATS}),
    ]:
        foreign = json.encode(dict(value, tools = tools))
        asserts.false(env, fact_hit(tag, foreign), "{}: a miss, not a crash".format(label))
        asserts.equals(env, None, fact_decode(foreign), "{}: does not decode".format(label))
    return unittest.end(env)

foreign_value_misses_test = unittest.make(_foreign_value_misses_test_impl)

def _golden_kinds_test_impl(ctx):
    env = unittest.begin(ctx)
    tag_value = json.decode(_decl_value())
    asserts.equals(env, {
        "bindings": [],
        "groups": [],
        "identifier": "ghcr.io/acme/jq:1.8",
        "kind": "tag",
        "lock": "",
        "name": "jq",
        "pins": _PINS,
        "platforms": _PLATS,
        "schema_version": 1,
        "tools": _decl_tools(),
        "v": 1,
    }, tag_value, "kind tag")
    asserts.equals(env, _PLATS, sorted(tag_value["tools"].keys()), "one tools key per platform")
    asserts.equals(env, tag_value, fact_decode(_decl_value()), "tag round-trips")

    pinned = _decl_tag(kind = "pinned", identifier = "ghcr.io/acme/jq:1.8@sha256:" + "a" * 64)
    asserts.equals(env, "pinned", json.decode(_decl_value(pinned))["kind"])
    asserts.equals(env, _PINS, json.decode(_decl_value(pinned))["pins"], "pinned records the platform manifest digests")

    files = [["registry.example/p/rig/tool.json", 412, -1288001112], ["registry.example/config.json", 2, 7]]
    index = _decl_tag(kind = "index", name = "tool", identifier = "registry.example/rig/tool:1.0.0", platforms = [_PLATS[0]], snapshot_files = files)
    value = json.decode(_decl_value(index, tools = {_PLATS[0]: [["tool", "binary"]]}, pins = {_PLATS[0]: _D1}, snapshot_files = files))
    asserts.equals(env, {"files": files}, value["snapshot"], "kind index holds the snapshot files")
    asserts.equals(env, {_PLATS[0]: _D1}, value["pins"])

    project = _decl_tag(kind = "project", name = "dev_tools", identifier = "", lock = "LOCK", groups = ["lint"], platforms = ["linux/amd64"])
    pvalue = json.decode(_decl_value(project, tools = {"linux/amd64": [["actionlint", "binary"]]}, pins = {}))
    asserts.equals(env, "LOCK", pvalue["lock"])
    asserts.false(env, "pins" in pvalue and pvalue["pins"] != {}, "a project fact holds no pins: the lock is the authority")
    return unittest.end(env)

def _bad_pin_test_impl(ctx):
    env = unittest.begin(ctx)
    good = json.decode(_decl_value())
    asserts.equals(env, good, fact_decode(json.encode(good)), "control: bare digests decode")
    for bad in ["ghcr.io/x@sha256:" + "1" * 64, "sha256:" + "G" * 64, "sha256:abc", "sha256:" + "1" * 65, ""]:
        broken = dict(good, pins = {_PLATS[0]: bad, _PLATS[1]: _D2})
        asserts.equals(env, None, fact_decode(json.encode(broken)), "a pin of '{}' is a miss".format(bad))
        asserts.false(env, fact_hit(_decl_tag(), json.encode(broken)), "and the fact misses")
    return unittest.end(env)

def _update_switch_test_impl(ctx):
    env = unittest.begin(ctx)
    for kind in ["tag", "pinned", "index", "project"]:
        tag = _decl_tag(kind = kind)
        stored = _decl_value(tag, pins = {} if kind == "project" else _PINS)
        asserts.true(env, fact_hit(tag, stored, update_names = []), "control: {} hits with no switch".format(kind))
        asserts.true(env, fact_hit(tag, stored, update_names = ["other"]), "{} hits when the switch names another hub".format(kind))
        named = fact_hit(tag, stored, update_names = ["jq"])
        asserts.equals(env, kind != "tag", named, "the switch naming the hub forces a miss for kind tag only ({})".format(kind))
    return unittest.end(env)

def _tree(files):
    """A fake snapshot directory: dict path -> text; returns (list_dir, read)."""

    def list_dir(rel):
        prefix = rel + "/" if rel else ""
        seen = {}
        for path in files:
            if path.startswith(prefix):
                head, sep, _ = path[len(prefix):].partition("/")
                seen[head] = bool(sep)
        return [struct(name = n, is_dir = d) for n, d in seen.items()]

    return list_dir, files.get

def _inputs(files):
    list_dir, read = _tree(files)
    return snapshot_inputs("tool", list_dir, read)

def _snapshot_inputs_test_impl(ctx):
    env = unittest.begin(ctx)
    tree = {"registry.example/p/rig/tool.json": "one", "registry.example/config.json": "{}", "top.json": "x"}
    first = _inputs(tree)
    asserts.equals(env, "", first.error)
    asserts.equals(env, [
        ["registry.example/config.json", 2, hash("{}")],
        ["registry.example/p/rig/tool.json", 3, hash("one")],
        ["top.json", 1, hash("x")],
    ], first.files, "every file at every depth, sorted by path")
    asserts.equals(env, [], _inputs({}).files, "an empty snapshot")
    changed = _inputs(dict(tree, **{"registry.example/p/rig/tool.json": "two"}))
    asserts.true(env, changed.files != first.files, "one file's text changes the inputs")
    appeared = _inputs(dict(tree, **{"registry.example/p/new.json": "{}"}))
    asserts.true(env, appeared.files != first.files, "a new file changes the inputs")
    index = _decl_tag(kind = "index", snapshot_files = first.files)
    stored = _decl_value(index, snapshot_files = first.files)
    asserts.true(env, fact_hit(index, stored), "control: the same inputs hit")
    asserts.false(env, fact_hit(_decl_tag(kind = "index", snapshot_files = changed.files), stored), "a changed file is a miss")
    asserts.false(env, fact_hit(_decl_tag(kind = "index", snapshot_files = appeared.files), stored), "an added file is a miss")
    asserts.false(env, fact_hit(_decl_tag(kind = "index", snapshot_files = first.files[:2]), stored), "a removed file is a miss")
    return unittest.end(env)

def _snapshot_paths_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", _inputs({"a/b.json": "x"}).error, "control")
    for bad in ["a\\b", "C:"]:
        got = _inputs({bad: "x"})
        asserts.true(env, got.error != "", "unsafe-path error for '{}'".format(bad))
    got = _inputs({"a/..": "x"})
    asserts.equals(env, "rules_ocx: 'tool': the index snapshot holds the path 'a/..', which is not a plain relative path", got.error, "unsafe-path error")
    for bad in ["../x", "/x", "a//b", "a\\b", "C:/x", "a/../b", ""]:
        files = [[bad, 1, 2]]
        value = json.decode(_decl_value(_decl_tag(kind = "index", snapshot_files = files), snapshot_files = files))
        asserts.equals(env, None, fact_decode(json.encode(value)), "a stored fact with '{}' is a miss".format(bad))
    return unittest.end(env)

def _root_manifest(root, index_digest):
    # `roots` holds the root digests; `index_digest` is the first root's image index.
    return struct(roots = [root], index_digest = index_digest)

def _same_index_test_impl(ctx):
    env = unittest.begin(ctx)
    one = "sha256:" + "9" * 64
    other = "sha256:" + "8" * 64
    asserts.equals(env, "", same_index_check("jq", [_root_manifest(_D1, one), _root_manifest(_D2, one)]), "one image index")
    asserts.equals(env, "", same_index_check("jq", [_root_manifest(_D1, None), _root_manifest(_D2, None)]), "no index digest at all")
    asserts.equals(
        env,
        "rules_ocx: the tag of 'jq' moved while it was resolved; run the update again",
        same_index_check("jq", [_root_manifest(_D1, one), _root_manifest(_D2, other)]),
        "moved-tag error for two image indexes",
    )
    for bad in [[], [_D1, _D2]]:
        asserts.equals(
            env,
            "rules_ocx: 'jq': ocx package vendor reported {} roots; a package needs exactly one".format(len(bad)),
            same_index_check("jq", [struct(roots = bad, index_digest = None)]),
            "root-count error, not an index error, for a manifest without exactly one root",
        )
    return unittest.end(env)

declaration_kind_test = unittest.make(_declaration_kind_test_impl)
declaration_key_test = unittest.make(_declaration_key_test_impl)
golden_kinds_test = unittest.make(_golden_kinds_test_impl)
bad_pin_test = unittest.make(_bad_pin_test_impl)
update_switch_test = unittest.make(_update_switch_test_impl)
snapshot_inputs_test = unittest.make(_snapshot_inputs_test_impl)
snapshot_paths_test = unittest.make(_snapshot_paths_test_impl)
same_index_test = unittest.make(_same_index_test_impl)

def _resolve_args_test_impl(ctx):
    env = unittest.begin(ctx)

    # The live vendor_args output of a manifest-only run: ocx refuses a link flag beside --manifest-only.
    built = vendor_args(struct(tier = "package", out = "/o", platform = "linux/amd64", groups = [], bindings = [], package = "ghcr.io/acme/jq:1.8", manifest_only = True))
    base = built.args
    asserts.equals(env, ["--format", "json", "package", "vendor", "-o", "/o", "-p", "linux/amd64", "ghcr.io/acme/jq:1.8"], base)
    tag = resolve_args("tag", base)
    asserts.equals(env, ["--format", "json", "--remote", "package", "vendor", "-o", "/o", "-p", "linux/amd64", "ghcr.io/acme/jq:1.8", "--manifest-only"], tag, "tag: --remote after --format json, then --manifest-only")
    asserts.false(env, "--frozen" in tag, "tag is never frozen")
    for kind in ["pinned", "project"]:
        got = resolve_args(kind, base)
        asserts.equals(env, base + ["--manifest-only"], got, kind)
    for flag in ["--symlink-mode", "--hardlink-mode"]:
        asserts.false(env, flag in tag, "no link flag beside --manifest-only: " + flag)
    frozen = ["--format", "json", "--index", "/snap", "--frozen", "package", "vendor", "-o", "/o"]
    got = resolve_args("index", frozen)
    asserts.equals(env, frozen + ["--manifest-only"], got, "index keeps what vendor_args gave")
    asserts.false(env, "--remote" in got)
    return unittest.end(env)

def _root_digest_test_impl(ctx):
    env = unittest.begin(ctx)
    ok = root_digest("jq", struct(roots = [_D1]))
    asserts.equals(env, struct(digest = _D1, error = ""), ok)
    for roots in [[], [_D1, _D2]]:
        got = root_digest("jq", struct(roots = roots))
        asserts.equals(env, "", got.digest)
        asserts.equals(env, "rules_ocx: 'jq': ocx package vendor reported {} roots; a package needs exactly one".format(len(roots)), got.error, "root-count error")
    return unittest.end(env)

def _pinned_identifier_test_impl(ctx):
    env = unittest.begin(ctx)
    a = "sha256:" + "a" * 64
    for identifier, want in [
        ("ghcr.io/acme/jq:1.8", "ghcr.io/acme/jq@" + _D1),
        ("ghcr.io/acme/jq:1.8@" + a, "ghcr.io/acme/jq@" + _D1),
        ("ghcr.io/acme/jq@" + a, "ghcr.io/acme/jq@" + _D1),
        ("ghcr.io/acme/jq", "ghcr.io/acme/jq@" + _D1),
        ("localhost:5000/rig/tool:1.0.0", "localhost:5000/rig/tool@" + _D1),
        ("localhost:5000/tool", "localhost:5000/tool@" + _D1),
    ]:
        asserts.equals(env, want, pinned_identifier(identifier, _D1), identifier)
    return unittest.end(env)

resolve_args_test = unittest.make(_resolve_args_test_impl)
root_digest_test = unittest.make(_root_digest_test_impl)
pinned_identifier_test = unittest.make(_pinned_identifier_test_impl)

def _result_lines_test_impl(ctx):
    env = unittest.begin(ctx)
    p0, p1 = _PLATS
    d3 = "sha256:" + "3" * 64
    old = _decl_value()

    # A first resolve prints nothing, with or without the switch.
    asserts.equals(env, [], result_lines("jq", "tag", None, old, []))
    asserts.equals(env, [], result_lines("jq", "tag", "{\"v\":", old, []), "a truncated stored fact is a first resolve")
    asserts.equals(env, [], result_lines("jq", "tag", None, old, ["jq"]))

    # A stored fact of another version or shape prints nothing.
    foreign = json.encode({"v": 2, "kind": "tag", "name": "jq"})
    asserts.equals(env, [], result_lines("jq", "tag", foreign, old, []))

    # One line per platform whose pin moved; a platform with no old pin is skipped.
    for kind in ["tag", "pinned", "index"]:
        files = [["a.json", 1, 2]] if kind == "index" else None
        tag = _decl_tag(kind = kind, snapshot_files = files)
        stored = _decl_value(tag)
        moved = _decl_value(tag, pins = {p0: _D1, p1: d3})
        asserts.equals(env, ["rules_ocx: jq {}: {} -> {}".format(p1, _D2, d3)], result_lines("jq", kind, stored, moved, []), kind)
        both = _decl_value(tag, pins = {p0: _D2, p1: d3})
        asserts.equals(env, ["rules_ocx: jq {}: {} -> {}".format(p0, _D1, _D2), "rules_ocx: jq {}: {} -> {}".format(p1, _D2, d3)], result_lines("jq", kind, stored, both, []), kind)
        one = _decl_value(_decl_tag(kind = kind, platforms = [p0], snapshot_files = files), pins = {p0: _D1})
        grown = _decl_value(tag, pins = {p0: _D1, p1: d3})
        asserts.equals(env, [], result_lines("jq", kind, one, grown, []), "a new platform has no old pin: " + kind)

    # A project fact names no pin; it says its tools were recomputed.
    proj = _decl_tag(kind = "project", lock = "a")
    stored = _decl_value(proj, pins = {})
    changed = _decl_value(_decl_tag(kind = "project", lock = "b"), pins = {})
    asserts.equals(env, ["rules_ocx: jq: tools recomputed from the new ocx.lock"], result_lines("jq", "project", stored, changed, []))

    # `unchanged` only for a declaration the switch names.
    asserts.equals(env, ["rules_ocx: jq: unchanged"], result_lines("jq", "tag", old, old, ["jq"]))
    asserts.equals(env, [], result_lines("jq", "tag", old, old, []))
    asserts.equals(env, [], result_lines("jq", "tag", old, old, ["other"]))
    return unittest.end(env)

def _update_warning_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "rules_ocx: RULES_OCX_UPDATE=jq,cmake is set; those tag declarations resolve again on every evaluation while it is set", update_warning("jq,cmake"))
    asserts.equals(env, "", update_warning(None))
    asserts.equals(env, "", update_warning(""))
    asserts.equals(env, "", update_warning(" , "))
    return unittest.end(env)

result_lines_test = unittest.make(_result_lines_test_impl)
update_warning_test = unittest.make(_update_warning_test_impl)

def facts_test_suite(name):
    """Instantiates the facts.bzl test suite.

    Args:
        name: name of the test suite target.
    """
    unittest.suite(name, key_test, hit_test, miss_test, populated_test, stored_shape_test, manifest_env_test, decode_test, update_names_test, declaration_kind_test, declaration_key_test, foreign_value_misses_test, golden_kinds_test, bad_pin_test, update_switch_test, snapshot_inputs_test, snapshot_paths_test, same_index_test, resolve_args_test, root_digest_test, pinned_identifier_test, result_lines_test, update_warning_test)
