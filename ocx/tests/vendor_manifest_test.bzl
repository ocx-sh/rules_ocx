# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Unit tests for ocx/private/vendor_manifest.bzl."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//ocx/private:set_repo.bzl", "cross_check")
load("//ocx/private:vendor_manifest.bzl", "parse_manifest", "tag_name_error")
load(":testdata/vendor_manifest_example.bzl", "EXAMPLE")
load(":testdata/vendor_manifest_only_example.bzl", "MANIFEST_ONLY")

_PKG = "p/1f2e3d4c5b6a7988"
_CONTENT = _PKG + "/c/"
_DIGEST = "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"

def _mutated(mutate, text = EXAMPLE):
    raw = json.decode(text)
    mutate(raw)
    return json.encode(raw)

def _vendor_package(raw):
    return raw["vendor"]["packages"][0]

def _with_links(links, platform = None):
    """Error of the example with `links` ([(path under content_dir, target)]) added as symlinks."""

    def mutate(raw):
        _vendor_package(raw)["symlinks"] += [{"path": _CONTENT + path, "link_target": target} for path, target in links]
        if platform:
            raw["platform"] = platform

    return parse_manifest(_mutated(mutate)).error

def _example_test_impl(ctx):
    env = unittest.begin(ctx)
    result = parse_manifest(EXAMPLE)
    asserts.equals(env, "", result.error)
    m = result.manifest
    asserts.equals(env, 1, m.schema_version)
    asserts.equals(env, "linux/amd64", m.platform)
    asserts.equals(env, [_DIGEST], m.roots)
    asserts.equals(env, None, m.index_digest, "the example's chain is empty")
    asserts.equals(env, [["cmake", "binary"], ["ctest", "binary"], ["cmake-gui", "entrypoint"]], m.rows)
    v = m.vendor
    asserts.equals(env, struct(symlink = "keep", hardlink = "keep"), v.link_modes)
    asserts.equals(env, 1, len(v.packages))
    pkg = v.packages[0]
    asserts.equals(env, _PKG, pkg.package_dir)
    asserts.equals(env, _PKG + "/c", pkg.content_dir)
    asserts.equals(env, _PKG + "/e", pkg.entrypoints_dir)
    asserts.equals(env, [struct(path = _CONTENT + "bin/cmake3", target = "cmake")], pkg.symlinks)
    asserts.equals(env, [struct(paths = [_CONTENT + "bin/cmake", _CONTENT + "bin/ctest"])], pkg.hardlinks)
    asserts.equals(env, [
        struct(name = "cmake", launcher_path = "l/cmake", record_path = "l/cmake.launch"),
        struct(name = "cmake-gui", launcher_path = "l/cmake-gui", record_path = "l/cmake-gui.launch"),
    ], v.launchers)
    return unittest.end(env)

def _schema_version_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "", parse_manifest(EXAMPLE).error, "control: schema_version 1 parses")
    for bad in ["2", "0", "3"]:
        result = parse_manifest(EXAMPLE.replace('"schema_version": 1', '"schema_version": ' + bad))
        asserts.true(env, "unsupported vendor manifest schema_version {}: this rules_ocx reads 1".format(bad) in result.error, "schema_version {} is refused: {}".format(bad, result.error))
        asserts.equals(env, None, result.manifest)
    text = parse_manifest(EXAMPLE.replace('"schema_version": 1', '"schema_version": "1"'))
    asserts.true(env, "no integer schema_version" in text.error, "a non-integer is refused: " + text.error)
    return unittest.end(env)

def _shape_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, parse_manifest("").error != "", "empty")
    asserts.true(env, parse_manifest("[]").error != "", "not an object")
    asserts.true(env, parse_manifest("{}").error != "", "no schema_version")
    asserts.true(env, parse_manifest(_mutated(lambda raw: raw.pop("platform"))).error != "", "missing platform")
    for key in ["digest", "identifier", "pinned_identifier"]:
        asserts.true(env, "missing field '{}'".format(key) in parse_manifest(_mutated(lambda raw: raw["packages"][0].pop(key))).error, "a manifest root without `{}` is refused".format(key))
        asserts.true(env, "missing field '{}'".format(key) in parse_manifest(_mutated(lambda raw: _vendor_package(raw).pop(key))).error, "a manifest vendor package without `{}` is refused".format(key))
    asserts.true(env, "missing field 'link_modes'" in parse_manifest(_mutated(lambda raw: raw["vendor"].pop("link_modes"))).error, "a manifest without `vendor.link_modes` is refused")
    asserts.true(env, "missing field 'link_target'" in parse_manifest(_mutated(lambda raw: _vendor_package(raw)["symlinks"][0].pop("link_target"))).error, "a symlink without `link_target` is refused")
    asserts.true(env, "missing field 'files'" in parse_manifest(_mutated(lambda raw: _vendor_package(raw)["hardlinks"][0].pop("files"))).error, "a hardlink group without `files` is refused")
    asserts.true(env, parse_manifest(_mutated(lambda raw: raw["packages"][0].pop("closure"))).error != "", "root without a closure")
    asserts.true(env, parse_manifest(_mutated(lambda raw: raw["vendor"].pop("launchers"))).error != "", "vendor without launchers")
    asserts.true(env, parse_manifest(_mutated(lambda raw: _vendor_package(raw).pop("symlinks"))).error != "", "vendor package without symlinks")
    asserts.true(env, parse_manifest(_mutated(lambda raw: _vendor_package(raw).update({"content_dir": 1}))).error != "", "mistyped content_dir")
    return unittest.end(env)

def _open_fields_test_impl(ctx):
    env = unittest.begin(ctx)

    def mutate(raw):
        raw["future_field"] = {"anything": 1}
        raw["packages"][0]["extra"] = True
        raw["vendor"]["link_modes"]["symlink"] = "a-mode-from-the-future"
        raw["vendor"]["launchers"][0]["extra"] = 1

    result = parse_manifest(_mutated(mutate))
    asserts.equals(env, "", result.error)
    asserts.equals(env, "a-mode-from-the-future", result.manifest.vendor.link_modes.symlink)
    return unittest.end(env)

def _platform_test_impl(ctx):
    env = unittest.begin(ctx)

    def key(platform):
        result = parse_manifest(_mutated(lambda raw: raw.update({"platform": platform})))
        return result.error or result.manifest.platform

    asserts.equals(env, "linux/arm64", key({"architecture": "arm64", "os": "linux"}))
    asserts.equals(env, "linux/arm64/v8", key({"architecture": "arm64", "os": "linux", "variant": "v8"}))
    asserts.equals(env, "linux/amd64+libc.musl", key({"architecture": "amd64", "os": "linux", "os.features": ["libc.musl"]}))
    asserts.equals(env, "linux/amd64/v3+libc.glibc,x.y", key({"architecture": "amd64", "os": "linux", "variant": "v3", "os.features": ["libc.glibc", "x.y"]}))
    asserts.equals(env, "linux/amd64", key({"architecture": "amd64", "os": "linux", "os.features": []}), "no features, no `+`")
    for bad in [
        {"os": "linux"},
        {"architecture": "amd64"},
        {"architecture": "amd/64", "os": "linux"},
        {"architecture": "amd64", "os": "linux", "os.features": ["a,b"]},
        {"architecture": "amd64", "os": "linux", "variant": "v+3"},
        {"architecture": "amd64", "os": ""},
        "linux/amd64",
    ]:
        asserts.true(env, parse_manifest(_mutated(lambda raw: raw.update({"platform": bad}))).error != "", "refused platform " + repr(bad))
    return unittest.end(env)

def _roots_and_rows_test_impl(ctx):
    env = unittest.begin(ctx)
    m = parse_manifest(MANIFEST_ONLY, manifest_only = True).manifest
    asserts.equals(env, "sha256:aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11", m.index_digest, "the image_index chain entry, not the manifest or config one")
    asserts.equals(env, [_DIGEST], m.roots)

    def two_roots(raw):
        second = json.decode(json.encode(raw["packages"][0]))
        second["digest"] = "sha256:" + "ab" * 32
        second["resolution"]["chain"] = []
        second["closure"]["surface"]["interface"].update({"binaries": [{"name": "ninja", "package": "x"}], "entrypoints": []})
        raw["packages"].append(second)

    both = parse_manifest(_mutated(two_roots, MANIFEST_ONLY), manifest_only = True).manifest
    asserts.equals(env, [_DIGEST, "sha256:" + "ab" * 32], both.roots)
    asserts.equals(env, [["cmake", "binary"], ["ctest", "binary"], ["cmake-gui", "entrypoint"], ["ninja", "binary"]], both.rows)
    asserts.equals(env, "sha256:aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11", both.index_digest, "the first root's")
    for name in ["BUILD", "a/b", ".."]:
        bad = _mutated(lambda raw: raw["packages"][0]["closure"]["surface"]["interface"].update({"binaries": [{"name": name, "package": "x"}]}))
        asserts.true(env, parse_manifest(bad).error != "", "refused row name " + repr(name))
    entry_point = parse_manifest(_mutated(lambda raw: raw["packages"][0]["closure"]["surface"]["interface"].update({"entrypoints": [{"name": "BUILD", "package": "x"}]}))).error
    asserts.true(env, entry_point.startswith("entry point name 'BUILD'"), entry_point)
    tool = parse_manifest(_mutated(lambda raw: raw["packages"][0]["closure"]["surface"]["interface"].update({"binaries": [{"name": "BUILD", "package": "x"}]}))).error
    asserts.true(env, tool.startswith("tool name 'BUILD'"), tool)
    asserts.true(env, parse_manifest(_mutated(lambda raw: raw["packages"][0]["resolution"]["chain"].append({"role": "image_index"}))).error != "", "a chain entry without a digest")
    return unittest.end(env)

def _manifest_only_test_impl(ctx):
    env = unittest.begin(ctx)
    ok = parse_manifest(MANIFEST_ONLY, manifest_only = True)
    asserts.equals(env, "", ok.error)
    asserts.equals(env, None, ok.manifest.vendor)
    full = parse_manifest(MANIFEST_ONLY)
    asserts.true(env, "no `vendor` object" in full.error, "a full run needs `vendor`: " + full.error)
    asserts.equals(env, None, full.manifest)
    asserts.equals(env, "", parse_manifest(EXAMPLE, manifest_only = True).error, "a vendor object is still read")
    return unittest.end(env)

def _symlink_target_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, _with_links([("l1", "/etc/passwd")]) != "", "absolute target")
    asserts.true(env, _with_links([("l1", "../../x")]) != "", "target escaping content_dir")
    asserts.true(env, _with_links([("l1", "bin/../../../../x")]) != "", "target climbing out in two steps")
    for bad in ["\\x", "C:\\x", "c:x", "../../../x"]:
        asserts.true(env, _with_links([("bin/l1", bad)]) != "", "refused target " + bad)
    for good in ["./cmake", "../bin/cmake", "a/b/../../cmake", "cmake"]:
        asserts.equals(env, "", _with_links([("bin/l1", good)]), "accepted target " + good)
    return unittest.end(env)

def _symlink_path_test_impl(ctx):
    env = unittest.begin(ctx)

    def at(path):
        return parse_manifest(_mutated(lambda raw: _vendor_package(raw)["symlinks"][0].update({"path": path}))).error

    asserts.true(env, at("p/other/x") != "", "link outside content_dir")
    asserts.true(env, at(_PKG + "/c") != "", "the content_dir itself")
    asserts.true(env, at("/abs/x") != "", "leading slash")

    # The newline and the backslash are refused by the label-safe allow-list, not by JSON, which carries both.
    for bad in ["../x", "a//x", "a/./x", "a/b:c", "a\\b", "a/\n/b", 'a/"b', "a/\303\251", "a/\t"]:
        asserts.true(env, at(_CONTENT + bad) != "", "refused path " + repr(bad))
    asserts.equals(env, "", at(_CONTENT + "packages/a b/c"), "a space is a legal character")
    return unittest.end(env)

def _windows_test_impl(ctx):
    env = unittest.begin(ctx)
    windows = {"architecture": "amd64", "os": "windows"}

    def check(mutate):
        def apply(raw):
            raw["platform"] = windows
            mutate(raw)

        return parse_manifest(_mutated(apply)).error

    refused = check(lambda raw: None)
    asserts.true(env, "Windows" in refused and "bin/cmake3" in refused and "kitware/cmake" in refused, "a Windows set that lists symlinks: " + refused)
    asserts.equals(env, "", check(lambda raw: _vendor_package(raw).update({"symlinks": []})), "no symlinks, no refusal")
    asserts.equals(env, "", parse_manifest(EXAMPLE).error, "linux keeps its symlinks")

    def file(path):
        return check(lambda raw: _vendor_package(raw).update({"symlinks": [], "hardlinks": [{"files": [_CONTENT + path, _CONTENT + "x"]}]}))

    asserts.true(env, file("a/CON.txt") != "", "device name")
    asserts.true(env, file("a/CON .txt") != "", "device name with a space before the extension")
    asserts.true(env, file("a/b.") != "", "trailing dot")
    asserts.equals(env, "", file("a/b"), "control")
    asserts.equals(env, "", parse_manifest(_mutated(lambda raw: _vendor_package(raw).update({"symlinks": [], "hardlinks": [{"files": [_CONTENT + "a/CON.txt", _CONTENT + "x"]}]}))).error, "linux keeps device names")
    return unittest.end(env)

def _conflicts_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, _with_links([("bin/cmake3", "cmake")]) != "", "the same link twice")
    asserts.true(env, _with_links([("bin/cmake", "x")]) != "", "a link on a hard-linked file")
    asserts.true(env, _with_links([("d", "bin"), ("d/x", "cmake")]) != "", "a link below a link")

    # A terminfo database holds `terminfo/E/Eterm` and `terminfo/e/eterm`: paths that differ only by case are distinct.
    asserts.equals(env, "", _with_links([("bin/CMAKE3", "cmake")]), "a case-differing link is distinct")
    asserts.equals(env, "", _with_links([("bin/l2", "cmake"), ("bin/l3", "cmake")]), "control: distinct links")
    return unittest.end(env)

def _containment_test_impl(ctx):
    env = unittest.begin(ctx)

    def check(mutate):
        return parse_manifest(_mutated(mutate)).error

    moved = parse_manifest(_mutated(lambda raw: _vendor_package(raw).update({"package_dir": "p/else"})))
    asserts.true(env, "content_dir" in moved.error, "content_dir outside package_dir: " + moved.error)
    asserts.true(env, check(lambda raw: _vendor_package(raw).update({"content_dir": "p/else/c"})) != "", "content_dir outside package_dir, the other way")
    asserts.true(env, check(lambda raw: _vendor_package(raw).update({"entrypoints_dir": "p/else/e"})) != "", "entrypoints_dir outside package_dir")
    asserts.equals(env, "", check(lambda raw: _vendor_package(raw).pop("entrypoints_dir")), "entrypoints_dir is optional")
    asserts.true(env, check(lambda raw: _vendor_package(raw)["hardlinks"][0].update({"files": ["p/else/a", "p/else/b"]})) != "", "hard-link paths outside content_dir")
    asserts.true(env, check(lambda raw: _vendor_package(raw)["hardlinks"][0].update({"files": [_CONTENT + "a"]})) != "", "a hard-link group of one")

    # No fixed prefix: every path moves under another top-level name, the relations hold.
    asserts.equals(env, "", parse_manifest(EXAMPLE.replace('"p/', '"v/')).error, "a package directory under another top-level name parses")
    return unittest.end(env)

def _chain_test_impl(ctx):
    env = unittest.begin(ctx)

    # A link that climbs, through a directory link, out of the content root.
    escape = _with_links([("a/b/c", "../.."), ("e", "a/b/c/../../x")])
    asserts.true(env, "resolves outside" in escape, "chain escapes: " + escape)

    # Controls: the same shapes that stay inside, and a plain sibling `..` link.
    asserts.equals(env, "", _with_links([("a/b/c", "../.."), ("e", "a/b/c/f")]), "chain stays inside")
    asserts.equals(env, "", _with_links([("lib/libfoo.so", "../lib64/libfoo.so")]), "ordinary relative link")
    asserts.true(env, _with_links([("a", "b"), ("b", "a")]) != "", "a link loop is refused")
    return unittest.end(env)

def _launcher_test_impl(ctx):
    env = unittest.begin(ctx)

    def check(mutate):
        return parse_manifest(_mutated(mutate)).error

    def name(value):
        return check(lambda raw: raw["vendor"]["launchers"][0].update({"name": value}))

    for bad in ["a/b", "..", "a\\b", "a:b", "", 'a"b', 1]:
        asserts.true(env, name(bad) != "", "refused launcher name " + repr(bad))
    asserts.equals(env, "", name("clang-format_19.1"))

    # A launcher named like a Bazel marker would turn its directory into a package.
    for marker in ["BUILD", "build.bazel", "Module.bazel", "REPO.bazel", "WORKSPACE", "workspace.bzlmod"]:
        asserts.true(env, "reserved" in name(marker), "refused reserved launcher name " + marker)
    asserts.true(env, "twice" in check(lambda raw: raw["vendor"]["launchers"].append(dict(raw["vendor"]["launchers"][0]))), "same launcher twice")
    moved = check(lambda raw: raw["vendor"]["launchers"][0].update({"record_path": "l/sub/cmake.launch"}))
    asserts.true(env, "record" in moved and "launcher" in moved, "a record outside its launcher's directory: " + moved)
    asserts.true(env, check(lambda raw: raw["vendor"]["launchers"][0].pop("record_path")) != "", "a launcher without its record")
    asserts.true(env, check(lambda raw: raw["vendor"]["launchers"][0].update({"launcher_path": "../x", "record_path": "../x.launch"})) != "", "launcher path keeps the per-path rules")
    asserts.equals(env, "", check(lambda raw: raw["vendor"]["launchers"][0].update({"launcher_path": _PKG + "/e/cmake", "record_path": _PKG + "/e/cmake.launch"})), "a launcher under a package's entrypoints_dir")
    return unittest.end(env)

def _tag_name_test_impl(ctx):
    env = unittest.begin(ctx)
    for bad in ["../x", "..", "a/b", "", ".", "a\\b"]:
        asserts.true(env, tag_name_error(bad) != "", "refused tag name " + repr(bad))
    asserts.equals(env, "", tag_name_error("tools"), "control")
    asserts.equals(env, "", tag_name_error("my_tools-2.0"), "control with punctuation")
    return unittest.end(env)

example_test = unittest.make(_example_test_impl)
schema_version_test = unittest.make(_schema_version_test_impl)
shape_test = unittest.make(_shape_test_impl)
_COMPANION = "p/2222222222222222"
_COMPANION_DIGEST = "sha256:2222222222222222222222222222222222222222222222222222222222222222"

def _patched_test_impl(ctx):
    """A patched tree: `patches` on a package row, and a companion row with no `entrypoints_dir`."""
    env = unittest.begin(ctx)
    identity = {"identifier": "ocx.sh/site/ca:1", "pinned_identifier": "ocx.sh/site/ca@" + _COMPANION_DIGEST, "digest": _COMPANION_DIGEST}

    def mutate(raw):
        _vendor_package(raw)["patches"] = [identity]
        raw["vendor"]["packages"].append(identity | {
            "package_dir": _COMPANION,
            "content_dir": _COMPANION + "/c",
            "symlinks": [],
            "hardlinks": [],
        })

    result = parse_manifest(_mutated(mutate))
    asserts.equals(env, "", result.error)
    m = result.manifest
    asserts.equals(env, 2, len(m.vendor.packages))
    asserts.equals(env, None, m.vendor.packages[1].entrypoints_dir, "a companion has no entrypoints_dir")
    asserts.equals(env, _PKG + "/e", m.vendor.packages[0].entrypoints_dir)

    # The report side equals the unpatched run's, so the fact still matches.
    unpatched = parse_manifest(EXAMPLE).manifest
    asserts.equals(env, unpatched.rows, m.rows)
    asserts.equals(env, unpatched.roots, m.roots)
    fact = struct(platform = m.platform, tools = m.rows, digest = _DIGEST, kind = "pinned", hub = "cmake")
    asserts.equals(env, "", cross_check(m, fact), "cross_check passes for a patched tree")

    # The companion row is checked like any other: its path must lie under its package_dir.
    def escaping(raw):
        mutate(raw)
        raw["vendor"]["packages"][1]["content_dir"] = "p/3333333333333333/c"

    asserts.true(env, parse_manifest(_mutated(escaping)).error != "", "a companion row is still checked")
    return unittest.end(env)

patched_test = unittest.make(_patched_test_impl)

open_fields_test = unittest.make(_open_fields_test_impl)
platform_test = unittest.make(_platform_test_impl)
roots_and_rows_test = unittest.make(_roots_and_rows_test_impl)
manifest_only_test = unittest.make(_manifest_only_test_impl)
symlink_target_test = unittest.make(_symlink_target_test_impl)
symlink_path_test = unittest.make(_symlink_path_test_impl)
windows_test = unittest.make(_windows_test_impl)
conflicts_test = unittest.make(_conflicts_test_impl)
containment_test = unittest.make(_containment_test_impl)
chain_test = unittest.make(_chain_test_impl)
launcher_test = unittest.make(_launcher_test_impl)
tag_name_test = unittest.make(_tag_name_test_impl)

def vendor_manifest_test_suite(name):
    """Instantiates the vendor_manifest.bzl test suite.

    Args:
        name: name of the test suite target.
    """
    unittest.suite(
        name,
        example_test,
        schema_version_test,
        shape_test,
        open_fields_test,
        patched_test,
        platform_test,
        roots_and_rows_test,
        manifest_only_test,
        symlink_target_test,
        symlink_path_test,
        windows_test,
        conflicts_test,
        containment_test,
        chain_test,
        launcher_test,
        tag_name_test,
    )
