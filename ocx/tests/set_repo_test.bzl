# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Unit tests for ocx/private/set_repo.bzl."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//ocx/private:repo_utils.bzl", "SYSEXIT_HINTS", "VENDOR_PATCHES_MIN_OCX", "make_isolated_ocx_env")
load("//ocx/private:set_repo.bzl", "build_file_content", "cross_check", "launcher_error", "link_error", "manifest_only_hint", "package_pinned", "reserved_moves", "set_reproducible", "vendor_args", "vendor_failure", "vendor_flag_hint", "walk_files")
load("//ocx/private:set_rules.bzl", "OcxSetInfo", "make_ocx_tool_rule", "ocx_set", "ocx_set_toolchain")
load("//ocx/private:vendor_manifest.bzl", "parse_manifest")
load(":testdata/vendor_manifest_example.bzl", "EXAMPLE")

_PKG = "p/1f2e3d4c5b6a7988/c"

# What the walk of the example's output directory finds: the hard-linked files
# (written as copies), the launchers and their records; the symlink is not on disk.
_FILES = [
    _PKG + "/bin/cmake",
    _PKG + "/bin/ctest",
    _PKG + "/share/doc.txt",
    "l/cmake",
    "l/cmake.launch",
    "l/cmake-gui",
    "l/cmake-gui.launch",
]

def _manifest(text = EXAMPLE):
    return parse_manifest(text).manifest

def _mutate_example(mutate):
    raw = json.decode(EXAMPLE)
    mutate(raw)
    return raw

def _walk_test_impl(ctx):
    env = unittest.begin(ctx)
    tree = {
        "l": [("cmake", False), ("deep", True)],
        "l/deep": [("x", False), ("deeper", True)],
        "l/deep/deeper": [("y", False)],
        "p": [("a", False)],
    }
    seen = []

    def list_dir(directory):
        seen.append(directory)
        return [struct(name = n, is_dir = d) for n, d in tree.get(directory, [])]

    asserts.equals(env, ["l/cmake", "l/deep/deeper/y", "l/deep/x", "p/a"], walk_files(list_dir, ["l", "p"]), "every depth, sorted")
    asserts.equals(env, [], walk_files(lambda _: [], ["l", "p"]), "absent roots: no files")
    return unittest.end(env)

def _reserved_moves_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], reserved_moves(_FILES).moves)
    files = [_PKG + "/Build.bazel", _PKG + "/a/b/WORKSPACE.bzlmod", _PKG + "/ok.txt", _PKG + "/x/build", _PKG + "/BUILD.bazel.in"]
    moves = reserved_moves(files)
    asserts.equals(env, "", moves.error)
    asserts.equals(env, [
        struct(src = _PKG + "/Build.bazel", dst = "_ocx_reserved/0"),
        struct(src = _PKG + "/a/b/WORKSPACE.bzlmod", dst = "_ocx_reserved/1"),
        struct(src = _PKG + "/x/build", dst = "_ocx_reserved/2"),
    ], moves.moves, "files order, every depth, ASCII case-insensitive")
    asserts.true(env, reserved_moves(["_ocx_reserved/x"]).error != "", "a top-level _ocx_reserved must be refused")
    asserts.true(env, reserved_moves(["_OCX_Reserved/x"]).error != "", "the stash name collides whatever the case")
    return unittest.end(env)

def _link_error_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", link_error(_manifest(), _FILES), "no walked file at a link path")
    link = _PKG + "/bin/cmake3"
    at = link_error(_manifest(), _FILES + [link])
    asserts.true(env, link in at, "a file at the link path: " + at)
    below = link_error(_manifest(), _FILES + [link + "/c"])
    asserts.true(env, link in below, "a file below the link path: " + below)
    asserts.equals(env, "", link_error(_manifest(), _FILES + [link + "x"]), "a sibling with the same prefix is no collision")
    return unittest.end(env)

def _reserved_link_test_impl(ctx):
    env = unittest.begin(ctx)

    # A declared link named like a Bazel marker is a rule output, never a source: it
    # cannot make its directory a package.
    def mutate(raw):
        raw["vendor"]["packages"][0]["symlinks"].append({"path": _PKG + "/bin/BUILD", "link_target": "cmake"})

    parsed = parse_manifest(json.encode(_mutate_example(mutate)))
    asserts.equals(env, "", parsed.error)
    files = _FILES + [_PKG + "/BUILD.bazel"]
    moves = reserved_moves(files).moves
    asserts.equals(env, [struct(src = _PKG + "/BUILD.bazel", dst = "_ocx_reserved/0")], moves, "the marker file is stashed; the link is no walked file")
    content = build_file_content(parsed.manifest, files, moves)
    asserts.true(env, '"' + _PKG + '/bin/BUILD": "cmake",' in content, "the link is declared in `links`")
    asserts.false(env, '":' + _PKG + '/bin/BUILD"' in content, "and is not a source label")
    asserts.false(env, '":' + _PKG + '/BUILD.bazel"' in content, "the stashed marker is not a source label either")
    return unittest.end(env)

def _launcher_error_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", launcher_error(_manifest(), _FILES))
    err = launcher_error(_manifest(), [f for f in _FILES if f != "l/cmake-gui.launch"])
    asserts.true(env, "cmake-gui" in err and "l/cmake-gui.launch" in err, err)
    return unittest.end(env)

def _build_file_test_impl(ctx):
    env = unittest.begin(ctx)
    content = build_file_content(_manifest(), _FILES, [])
    asserts.true(env, _PKG + "/bin/cmake3" in content, "declared link at its path")
    asserts.true(env, '":' + _PKG + '/share/doc.txt",' in content, "a file label")
    asserts.false(env, '":' + _PKG + '/share",' in content, "no directory label")
    asserts.true(env, '":l/cmake.launch",' in content, "the record is a source beside its launcher")
    return unittest.end(env)

_GOLDEN = """# Generated by rules_ocx from manifest.json. Do not edit.
load("DEFS", "ocx_set", "ocx_set_toolchain")

package(default_visibility = ["//visibility:public"])

ocx_set(
    name = "set",
    srcs = [
        ":p/1f2e3d4c5b6a7988/c/bin/cmake",
        ":p/1f2e3d4c5b6a7988/c/bin/ctest",
        ":p/1f2e3d4c5b6a7988/c/share/doc.txt",
        ":l/cmake",
        ":l/cmake.launch",
        ":l/cmake-gui",
        ":l/cmake-gui.launch",
    ],
    links = {
        "p/1f2e3d4c5b6a7988/c/bin/cmake3": "cmake",
    },
    reserved = {},
    tools = {
        "cmake": [
            "l/cmake",
            "l/cmake.launch",
        ],
        "cmake-gui": [
            "l/cmake-gui",
            "l/cmake-gui.launch",
        ],
    },
)

ocx_set_toolchain(
    name = "toolchain_impl",
    set = ":set",
)
""".replace("DEFS", str(Label("//ocx:defs.bzl")))

def _build_file_golden_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, _GOLDEN, build_file_content(_manifest(), _FILES, []))
    return unittest.end(env)

def _build_file_reserved_test_impl(ctx):
    env = unittest.begin(ctx)

    # A reserved file beside others: only it moves, the rest keep file labels.
    files = _FILES + [_PKG + "/share/BUILD", _PKG + "/bin/build"]
    moves = reserved_moves(files).moves
    asserts.equals(env, [
        struct(src = _PKG + "/share/BUILD", dst = "_ocx_reserved/0"),
        struct(src = _PKG + "/bin/build", dst = "_ocx_reserved/1"),
    ], moves)
    content = build_file_content(_manifest(), files, moves)
    asserts.true(env, '":' + _PKG + '/share/doc.txt",' in content)
    asserts.false(env, '":' + _PKG + '/share/BUILD",' in content, "the moved file is not a source")
    asserts.true(env, '":_ocx_reserved/0",' in content, "the stash is a source")
    asserts.true(env, '"_ocx_reserved/0": "' + _PKG + '/share/BUILD",' in content)
    return unittest.end(env)

def _build_file_quoting_test_impl(ctx):
    env = unittest.begin(ctx)

    # An apostrophe or a double quote in a walked name must survive the quoting.
    odd = [_PKG + "/bin/a'b $x", _PKG + '/bin/q"x']
    content = build_file_content(_manifest(), _FILES + odd, [])
    asserts.true(env, repr(":" + odd[0]) in content)
    asserts.true(env, repr(":" + odd[1]) in content)
    return unittest.end(env)

def _pinned_test_impl(ctx):
    env = unittest.begin(ctx)
    digest = "1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
    asserts.true(env, package_pinned("ocx.sh/a/b:1@sha256:" + digest))
    asserts.false(env, package_pinned("ocx.sh/a/b:1"))
    asserts.false(env, package_pinned("ocx.sh/a/b:1@sha256:"), "no digest")
    asserts.false(env, package_pinned("ocx.sh/a/b:1@sha256:abc"), "short digest")
    asserts.false(env, package_pinned("ocx.sh/a/b:1@sha256:" + digest.upper()), "uppercase")
    return unittest.end(env)

def _failure_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", vendor_failure(["vendor"], 0, ""))
    text = vendor_failure(["vendor", "-o", "x"], 65, "lock out of date\n")
    asserts.true(env, "exit 65" in text and "lock out of date" in text and "ocx lock" in text, text)
    asserts.true(env, vendor_failure(["vendor"], 2, "") != "", "an unmapped code still fails")

    # A failed set fetch of a pinned manifest may mean the registry dropped it.
    head = "hint: the platform manifest MODULE.bazel.lock pins for 'jq' may be gone from the registry; "
    fixes = {"tag": "run bazel mod deps --lockfile_mode=update --repo_env=RULES_OCX_UPDATE=jq", "pinned": "pin another digest in the identifier"}
    for kind, fix in fixes.items():
        asserts.true(env, head + fix in vendor_failure(["vendor"], 69, "unreachable", kind, "jq"), "{}: the registry hint for exit 69".format(kind))
    for code in [75, 79]:
        asserts.true(env, head + fixes["tag"] in vendor_failure(["vendor"], code, "gone", "tag", "jq"), "the registry hint for exit {}".format(code))

    # Any other code names its own cause, which the hint would hide.
    for code in [64, 65, 74, 77, 78, 80, 81, 82]:
        asserts.false(env, head in vendor_failure(["vendor"], code, "its own cause", "tag", "jq"), "no hint on exit {}".format(code))
    asserts.false(env, head in vendor_failure(["vendor"], 69, "unreachable", "project", "jq"), "no hint under project")
    asserts.false(env, head in vendor_failure(["vendor"], 69, "unreachable", "index", "jq"), "no hint under index")
    return unittest.end(env)

_TOOLS = [["cmake", "binary"], ["ctest", "binary"], ["cmake-gui", "entrypoint"]]

def _fact(platform, tools):
    return struct(platform = platform, tools = tools, digest = "", kind = "", hub = "")

def _cross_check_test_impl(ctx):
    env = unittest.begin(ctx)
    m = _manifest()
    ok = _fact(m.platform, _TOOLS)
    asserts.equals(env, "", cross_check(m, ok))
    tampered = _fact(m.platform, [["cmak3", "binary"], ["ctest", "binary"], ["cmake-gui", "entrypoint"]])
    asserts.true(env, "bazel mod deps --lockfile_mode=update" in cross_check(m, tampered))
    kind = _fact(m.platform, [["cmake", "entrypoint"], ["ctest", "binary"], ["cmake-gui", "entrypoint"]])
    asserts.true(env, "bazel mod deps --lockfile_mode=update" in cross_check(m, kind), "a kind difference")
    unsorted = _fact(m.platform, list(reversed(_TOOLS)))
    asserts.equals(env, "", cross_check(m, unsorted), "order is not part of the fact")

    # The manifest must be for the platform asked for, not the one it claims.
    other = _fact("darwin/arm64", _TOOLS)
    asserts.true(env, "darwin/arm64" in cross_check(m, other) and m.platform in cross_check(m, other), "a manifest for another platform")

    # An empty record is a record: a manifest holding tools disagrees with it.
    asserts.true(env, cross_check(m, _fact(m.platform, [])) != "", "empty expectations are still checked")
    return unittest.end(env)

def _manifest_only_args_test_impl(ctx):
    env = unittest.begin(ctx)
    planned = vendor_args(struct(tier = "package", out = "out", platform = "linux/amd64", groups = [], bindings = [], package = "ocx.sh/a/b:1", manifest_only = True))
    asserts.equals(env, ["--format", "json", "package", "vendor", "-o", "out", "-p", "linux/amd64", "ocx.sh/a/b:1"], planned.args, "ocx refuses a link flag beside --manifest-only")
    return unittest.end(env)

def _vendor_args_test_impl(ctx):
    env = unittest.begin(ctx)
    project = vendor_args(struct(
        tier = "project",
        out = "out",
        platform = "linux/amd64",
        groups = ["a", "b"],
        bindings = ["cmake", "ninja"],
        package = "",
    ))
    asserts.equals(env, "", project.error)
    asserts.equals(
        env,
        ["--format", "json", "vendor", "-o", "out", "-p", "linux/amd64", "--symlink-mode", "skip", "--hardlink-mode", "copy", "-g", "a", "-g", "b", "cmake", "ninja"],
        project.args,
    )
    package = vendor_args(struct(
        tier = "package",
        out = "out",
        platform = "linux/amd64",
        groups = [],
        bindings = [],
        package = "ocx.sh/kitware/cmake:3.31.6",
    ))
    asserts.equals(env, "", package.error)
    asserts.equals(
        env,
        ["--format", "json", "package", "vendor", "-o", "out", "-p", "linux/amd64", "--symlink-mode", "skip", "--hardlink-mode", "copy", "ocx.sh/kitware/cmake:3.31.6"],
        package.args,
    )

    rooted = vendor_args(struct(
        tier = "project",
        out = "out",
        platform = "linux/amd64",
        groups = [],
        bindings = [],
        package = "",
        project = "/w/ocx.toml",
        index = "/w/index",
        blob_dirs = ["/w/b1", "/w/b2"],
    ))
    asserts.equals(
        env,
        ["--format", "json", "--project", "/w/ocx.toml", "--index", "/w/index", "--blob-dir", "/w/b1", "--blob-dir", "/w/b2", "vendor", "-o", "out", "-p", "linux/amd64", "--symlink-mode", "skip", "--hardlink-mode", "copy"],
        rooted.args,
        "root flags precede the verb",
    )
    asserts.true(env, vendor_args(struct(tier = "package", out = "o", platform = "p", groups = [], bindings = [], package = "")).error != "")

    # A binding or group starting with `-` would read as an ocx flag.
    for field in ["bindings", "groups"]:
        values = {"bindings": [], "groups": []} | {field: ["-x"]}
        flagged = vendor_args(struct(tier = "project", out = "o", platform = "p", package = "", **values))
        asserts.true(env, "-x" in flagged.error and field[:-1] in flagged.error, "{}: '{}'".format(field, flagged.error))
        asserts.equals(env, [], flagged.args, field)
    return unittest.end(env)

# ---- The root digest clause, per-kind tails, empty expected values, vendor argv per kind. ----

_ROOT = "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
_OTHER = "sha256:" + "a" * 64

def _root_manifest():
    return _manifest()

def _expect(m, kind, digest = _ROOT, hub = "jq"):
    return struct(platform = m.platform, tools = _TOOLS, digest = digest, kind = kind, hub = hub)

def _root_digest_test_impl(ctx):
    env = unittest.begin(ctx)
    m = _root_manifest()
    asserts.equals(env, "", cross_check(m, _expect(m, "tag")), "control: the recorded digest matches")
    clause = "the root package is {} where the fact recorded {}".format(_ROOT, _OTHER)
    tag = cross_check(m, _expect(m, "tag", digest = _OTHER))
    asserts.true(env, clause in tag, "the clause is named: " + tag)
    asserts.true(env, tag.endswith("run bazel mod deps --lockfile_mode=update --repo_env=RULES_OCX_UPDATE=jq"), "tag tail: " + tag)
    pinned = cross_check(m, _expect(m, "pinned", digest = _OTHER))
    asserts.true(env, clause in pinned, "the clause is named: " + pinned)
    asserts.true(env, pinned.endswith("run bazel mod deps --lockfile_mode=update"), "pinned tail: " + pinned)
    index = cross_check(m, _expect(m, "index", digest = _OTHER, hub = "tool"))
    asserts.true(env, clause in index, index)
    asserts.true(env, index.endswith("the snapshot changed outside the update: run bazel run @tool//:update or restore the snapshot"), "index tail: " + index)
    project = cross_check(m, _expect(m, "project", digest = _OTHER))
    asserts.true(env, project.endswith("run bazel mod deps --lockfile_mode=update"), "project tail: " + project)
    head = "the vendored set for {} disagrees with the fact in MODULE.bazel.lock: ".format(m.platform)
    asserts.true(env, head in cross_check(m, _expect(m, "tag", digest = _OTHER)), "the head is kept")
    return unittest.end(env)

def _empty_expected_test_impl(ctx):
    env = unittest.begin(ctx)
    m = _root_manifest()
    asserts.equals(env, "", cross_check(m, _expect(m, "project", digest = "")), "an empty digest is skipped")
    asserts.true(env, cross_check(m, _expect(m, "index", digest = _OTHER)) != "", "control: a recorded digest is still compared")
    return unittest.end(env)

def _vendor_argv_kinds_test_impl(ctx):
    env = unittest.begin(ctx)
    digest_package = "ghcr.io/acme/jq@" + _ROOT

    def argv(kind, package, **extra):
        return vendor_args(struct(
            tier = "package",
            kind = kind,
            out = "out",
            platform = "linux/amd64",
            groups = [],
            bindings = [],
            package = package,
            **extra
        ))

    common = ["-o", "out", "-p", "linux/amd64", "--symlink-mode", "skip", "--hardlink-mode", "copy"]
    for kind in ["tag", "pinned"]:
        planned = argv(kind, digest_package, index = "/w/routing")
        asserts.equals(env, "", planned.error)
        asserts.equals(env, ["--format", "json", "--index", "/w/routing", "package", "vendor"] + common + [digest_package], planned.args, "{}: the pinned identifier with -p, routing index, no --remote, no --frozen".format(kind))
        asserts.false(env, "--remote" in planned.args or "--frozen" in planned.args, kind)
    indexed = argv("index", "ghcr.io/acme/jq:1.8", index = "/w/snapshot")
    asserts.equals(env, ["--format", "json", "--frozen", "--index", "/w/snapshot", "package", "vendor"] + common + ["ghcr.io/acme/jq:1.8"], indexed.args, "index keeps --index --frozen")
    bad = argv("tag", "-x")
    asserts.true(env, "must start with a letter or digit" in bad.error and "-x" in bad.error, "a value starting with - never reaches argv: '{}'".format(bad.error))
    return unittest.end(env)

def _vendor_identifier_test_impl(ctx):
    env = unittest.begin(ctx)

    def package(kind, identifier):
        return vendor_args(struct(
            tier = "package",
            kind = kind,
            hub = "jq",
            out = "out",
            platform = "linux/amd64",
            groups = [],
            bindings = [],
            package = identifier,
        ))

    # The extension hands over the pinned identifier; the set rule vendors it as given.
    for kind in ["tag", "pinned", "index"]:
        for identifier in ["ghcr.io/acme/jq:1.8", "ghcr.io/acme/jq@" + _ROOT]:
            asserts.equals(env, identifier, package(kind, identifier).args[-1], "{} {}".format(kind, identifier))
    err = package("tag", "-x").error
    asserts.equals(env, "rules_ocx: 'jq': the identifier '-x' must start with a letter or digit", err)
    asserts.true(env, package("tag", "éx/jq").error != "", "a non-ASCII first character is refused")
    return unittest.end(env)

root_digest_test = unittest.make(_root_digest_test_impl)
empty_expected_test = unittest.make(_empty_expected_test_impl)
vendor_argv_kinds_test = unittest.make(_vendor_argv_kinds_test_impl)
vendor_identifier_test = unittest.make(_vendor_identifier_test_impl)

reserved_moves_test = unittest.make(_reserved_moves_test_impl)
link_error_test = unittest.make(_link_error_test_impl)
reserved_link_test = unittest.make(_reserved_link_test_impl)
build_file_test = unittest.make(_build_file_test_impl)
build_file_golden_test = unittest.make(_build_file_golden_test_impl)
build_file_reserved_test = unittest.make(_build_file_reserved_test_impl)
build_file_quoting_test = unittest.make(_build_file_quoting_test_impl)
cross_check_test = unittest.make(_cross_check_test_impl)
walk_test = unittest.make(_walk_test_impl)
launcher_error_test = unittest.make(_launcher_error_test_impl)
manifest_only_args_test = unittest.make(_manifest_only_args_test_impl)
pinned_test = unittest.make(_pinned_test_impl)

def _manifest_only_hint_test_impl(ctx):
    env = unittest.begin(ctx)
    tag = struct(name = "jq", index = "//snap:index", package = "ocx.sh/jq:1")

    # Which (kind, code) pairs earn the extra hint: spelled out here, so the
    # gate of the function cannot widen or narrow without this list moving.
    gated = {
        "tag": [69, 75, 81],
        "index": [81],
        "pinned": [],
        "project": [],
    }
    fragment = {
        "tag": "MODULE.bazel.lock holds no digests for 'jq'; resolve the tag once online",
        "index": "the index snapshot //snap:index has no entry for ocx.sh/jq:1; run bazel run @jq//:update",
    }

    # Every code a hint exists for, plus the unclassified failure and a code no table holds.
    for kind, codes in gated.items():
        for code in sorted(SYSEXIT_HINTS.keys()) + [1, 2, 99]:
            got = manifest_only_hint(kind, code, tag)
            if code in codes:
                asserts.true(env, fragment[kind] in got, "{} exit {}: the hint".format(kind, code))
            else:
                asserts.equals(env, "", got, "{} exit {}: no hint".format(kind, code))
    return unittest.end(env)

failure_test = unittest.make(_failure_test_impl)
manifest_only_hint_test = unittest.make(_manifest_only_hint_test_impl)
vendor_args_test = unittest.make(_vendor_args_test_impl)

def _patches_args(tier, **kwargs):
    base = dict(tier = tier, out = "out", platform = "linux/amd64", groups = [], bindings = [], package = "ocx.sh/a/b:1" if tier == "package" else "")
    return vendor_args(struct(**(base | kwargs)))

def _vendor_args_patches_four_states_test_impl(ctx):
    env = unittest.begin(ctx)
    links = ["--symlink-mode", "skip", "--hardlink-mode", "copy"]
    heads = {
        "project": ["--format", "json", "vendor", "-o", "out", "-p", "linux/amd64"] + links,
        "package": ["--format", "json", "package", "vendor", "-o", "out", "-p", "linux/amd64"] + links,
    }
    tails = {"project": [], "package": ["ocx.sh/a/b:1"]}
    states = {
        "absent": ({}, []),
        "auto": ({"patches": "auto"}, []),
        "on": ({"patches": "on"}, ["--vendor-patches"]),
        "off": ({"patches": "off"}, ["--no-vendor-patches"]),
    }
    for tier in ["project", "package"]:
        for state, (kwargs, flag) in states.items():
            planned = _patches_args(tier, **kwargs)
            asserts.equals(env, "", planned.error, "{} {}".format(tier, state))
            asserts.equals(env, heads[tier] + flag + tails[tier], planned.args, "{} {}".format(tier, state))
    bad = _patches_args("project", patches = "maybe")
    asserts.true(env, "maybe" in bad.error, "an unknown value is refused")
    asserts.equals(env, [], bad.args)
    return unittest.end(env)

def _manifest_only_args_carry_no_patches_flag_test_impl(ctx):
    env = unittest.begin(ctx)
    for tier in ["project", "package"]:
        plain = _patches_args(tier, manifest_only = True)
        for patches in ["auto", "on", "off"]:
            planned = _patches_args(tier, manifest_only = True, patches = patches)
            asserts.equals(env, plain.args, planned.args, "{} {}: the manifest-only argv does not move".format(tier, patches))
            for flag in ["--vendor-patches", "--no-vendor-patches"]:
                asserts.false(env, flag in planned.args, "{} {}: {}".format(tier, patches, flag))
    return unittest.end(env)

vendor_args_patches_four_states_test = unittest.make(_vendor_args_patches_four_states_test_impl)
manifest_only_args_carry_no_patches_flag_test = unittest.make(_manifest_only_args_carry_no_patches_flag_test_impl)

def _set_reproducible_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, set_reproducible(True, "auto", ""), "control: pinned, auto, no variable")
    asserts.true(env, set_reproducible(True, "off", ""), "off")
    asserts.true(env, set_reproducible(True, "off", "1"), "off ignores the variable: the flag wins")
    asserts.false(env, set_reproducible(False, "auto", ""), "an unpinned root")
    asserts.false(env, set_reproducible(False, "off", ""), "an unpinned root, off")
    asserts.false(env, set_reproducible(True, "on", ""), "on")
    asserts.false(env, set_reproducible(True, "on", "1"), "on with the variable")
    asserts.false(env, set_reproducible(True, "auto", "1"), "auto with the variable")
    asserts.false(env, set_reproducible(True, "auto", "0"), "auto with any non-empty value")
    asserts.false(env, set_reproducible(True, "auto", "", configured = True), "a configured source, auto")
    asserts.false(env, set_reproducible(True, "off", "", configured = True), "a configured source, off")
    return unittest.end(env)

set_reproducible_test = unittest.make(_set_reproducible_test_impl)

def _sysexit_hint_unknown_vendor_flag_test_impl(ctx):
    env = unittest.begin(ctx)
    base = ["--format", "json", "vendor", "-o", "out", "-p", "linux/amd64"]
    for flag in ["--vendor-patches", "--no-vendor-patches"]:
        stderr = "error: unexpected argument '{}' found".format(flag)
        text = vendor_failure(base + [flag], 64, stderr)
        asserts.true(env, "this ocx does not know " + flag in text, flag + ": " + text)
        asserts.true(env, "ocx " + VENDOR_PATCHES_MIN_OCX + " or newer" in text, flag + " names the version")
        asserts.true(env, "patches = \"auto\"" in text, flag + " names the way out")
        asserts.true(env, SYSEXIT_HINTS[64] in text, flag + " keeps the exit hint")

        # Only the flag named in the answer, in the exit that carries it.
        asserts.equals(env, "", vendor_flag_hint(base + [flag], 64, "error: invalid platform"), flag + ": another usage error")
        asserts.equals(env, "", vendor_flag_hint(base + [flag], 78, stderr), flag + ": another code")
        asserts.equals(env, "", vendor_flag_hint(base, 64, stderr), flag + ": the flag was not given")
    asserts.equals(env, "", vendor_flag_hint(base + ["--no-vendor-patches"], 64, "unexpected argument '--vendor-patches'"), "the other flag")
    return unittest.end(env)

sysexit_hint_unknown_vendor_flag_test = unittest.make(_sysexit_hint_unknown_vendor_flag_test_impl)

_SET = "ocx/tests/testdata/set/"

def _isolated_env_test_impl(ctx):
    env = unittest.begin(ctx)
    read = []
    watched = []

    def getenv(key):
        read.append(key)
        return {
            "OCX_HOME": "/client/home",
            "OCX_OFFLINE": "1",
            "OCX_AUTH_X_TOKEN": "s3cret",
            "HOME": "/home/u",
            "XDG_CONFIG_HOME": "/home/u/.config",
        }.get(key)

    rctx = struct(
        os = struct(name = "Linux"),
        getenv = getenv,
        path = lambda p: "/repo/" + str(p),
        watch = watched.append,
        attr = struct(
            no_config = False,
            config = None,
            allow_unverified = False,
            allow_yanked = False,
        ),
    )
    result = make_isolated_ocx_env(rctx, "/repo/.scratch")
    asserts.equals(env, "/repo/.scratch", result.env["OCX_HOME"], "a fresh home, not the client's")
    asserts.equals(env, "/repo/.scratch", result.home)
    asserts.equals(env, "1", result.env["OCX_OFFLINE"], "site rows are forwarded")
    asserts.false(env, "OCX_AUTH_X_TOKEN" in result.env, "no credential variable")
    asserts.false(env, "OCX_HOME" in read, "the client's OCX_HOME is never read")
    asserts.equals(env, [], [k for k in read if "TOKEN" in k or "KEY" in k or "PASSWORD" in k or "AUTH" in k or "SECRET" in k], "no secret read through getenv")
    asserts.false(env, [w for w in watched if "/client/home" in w], "the client's home is never watched: {}".format(watched))
    asserts.true(env, [w for w in watched if w.startswith("/home/u/")], "the user config tier is watched: {}".format(watched))
    asserts.equals(env, "0", result.env["OCX_NO_VERIFY"])
    return unittest.end(env)

isolated_env_test = unittest.make(_isolated_env_test_impl)

# A rule cannot be created from a macro, so the tool rule is bound to its
# toolchain type here, at load time.
_test_tool = make_ocx_tool_rule(Label("//ocx/tests:set_repo_tests_type"))

def _set_analysis_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    runfiles = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    for path in ["lib/real.txt", "share/doc.txt", "bin/foo.exe", "bin/foo.exe.launch", "_ocx_reserved/0"]:
        asserts.true(env, _SET + path in runfiles, "runfiles hold " + path)

    # Declared in this package, never through root_symlinks of another repository.
    asserts.true(env, _SET + "lib/alias.txt" in runfiles, "the declared link")
    asserts.true(env, _SET + "lib/BUILD" in runfiles, "the reserved file restored at its original path")
    outputs = {o.short_path: a.mnemonic for a in analysistest.target_actions(env) for o in a.outputs.to_list()}
    asserts.equals(env, "UnresolvedSymlink", outputs.get(_SET + "lib/alias.txt"))
    asserts.equals(env, "Symlink", outputs.get(_SET + "lib/BUILD"))
    info = target[OcxSetInfo]
    asserts.equals(env, ["foo.exe"], info.tools.keys())
    asserts.equals(env, _SET + "bin/foo.exe", info.tools["foo.exe"].launcher.short_path)
    asserts.equals(env, _SET + "bin/foo.exe.launch", info.tools["foo.exe"].record.short_path)
    asserts.true(env, _SET + "lib/alias.txt" in [f.short_path for f in info.files.to_list()])
    return analysistest.end(env)

def _tool_analysis_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, ["ocx/tests/foo.exe", "ocx/tests/foo.exe.launch"], sorted([f.short_path for f in target[DefaultInfo].files.to_list()]), "both links in the tool's own package")
    asserts.equals(env, "ocx/tests/foo.exe", target[DefaultInfo].files_to_run.executable.short_path)
    runfiles = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    for path in [_SET + "lib/real.txt", _SET + "lib/alias.txt", _SET + "bin/foo.exe.launch", "ocx/tests/foo.exe.launch"]:
        asserts.true(env, path in runfiles, "the tool carries the set's runfiles: " + path)
    return analysistest.end(env)

_set_analysis_test = analysistest.make(_set_analysis_impl)
_tool_analysis_test = analysistest.make(
    _tool_analysis_impl,
    config_settings = {"//command_line_option:extra_toolchains": [str(Label("//ocx/tests:set_repo_tests_tc"))]},
)

def set_repo_test_suite(name):
    """Instantiates the set_repo.bzl test suite.

    Args:
        name: name of the test suite target.
    """
    ocx_set(
        name = name + "_set",
        srcs = [
            ":testdata/set/lib/real.txt",
            ":testdata/set/share/doc.txt",
            ":testdata/set/bin/foo.exe",
            ":testdata/set/bin/foo.exe.launch",
            ":testdata/set/_ocx_reserved/0",
        ],
        links = {"testdata/set/lib/alias.txt": "real.txt"},
        reserved = {"testdata/set/_ocx_reserved/0": "testdata/set/lib/BUILD"},
        tools = {"foo.exe": ["testdata/set/bin/foo.exe", "testdata/set/bin/foo.exe.launch"]},
        tags = ["manual"],
    )
    ocx_set_toolchain(name = name + "_impl", set = ":" + name + "_set", tags = ["manual"])
    native.toolchain_type(name = name + "_type")
    native.toolchain(name = name + "_tc", toolchain_type = ":" + name + "_type", toolchain = ":" + name + "_impl")
    _test_tool(name = name + "_tool", tool = "foo.exe", tags = ["manual"])
    _set_analysis_test(name = name + "_set_analysis_test", target_under_test = ":" + name + "_set")
    _tool_analysis_test(name = name + "_tool_analysis_test", target_under_test = ":" + name + "_tool")
    unittest.suite(
        name + "_unit",
        reserved_moves_test,
        link_error_test,
        reserved_link_test,
        build_file_test,
        build_file_golden_test,
        build_file_reserved_test,
        build_file_quoting_test,
        cross_check_test,
        walk_test,
        launcher_error_test,
        manifest_only_args_test,
        pinned_test,
        failure_test,
        manifest_only_hint_test,
        vendor_args_test,
        vendor_args_patches_four_states_test,
        manifest_only_args_carry_no_patches_flag_test,
        set_reproducible_test,
        sysexit_hint_unknown_vendor_flag_test,
        isolated_env_test,
        root_digest_test,
        empty_expected_test,
        vendor_argv_kinds_test,
        vendor_identifier_test,
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_unit", ":" + name + "_set_analysis_test", ":" + name + "_tool_analysis_test"],
    )
