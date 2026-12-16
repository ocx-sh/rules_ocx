# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Reader of the `ocx vendor` manifest (`manifest.json`, schema_version 1).

Only what rules_ocx consumes is exposed: the roots, the index digest, the
`[name, kind]` rows of the interface surface and the `vendor` object. The rest
of the inspect report is left alone: each launcher applies the environment its
own `.launch` record lists.

The manifest is untrusted input: ocx wrote it, but the directory it sits in is
a build input a person can edit. Every path becomes a label or a symlink in a
generated BUILD file, so each one is checked before it reaches a caller.

No path has a fixed prefix: ocx chooses its layout, so only the relations
between fields are checked (a content directory inside its package directory,
a record beside its launcher, a link inside its content directory).
"""

visibility(["//ocx", "//ocx/tests"])

# Windows reserved device names matched on the stem.
_DEVICES = ["CON", "PRN", "AUX", "NUL"] + [
    "COM" + str(n)
    for n in range(1, 10)
] + [
    "LPT" + str(n)
    for n in range(1, 10)
]

# Names Bazel reads as package or workspace markers, compared in lower case.
RESERVED_NAMES = ["build", "build.bazel", "module.bazel", "repo.bazel", "workspace", "workspace.bazel", "workspace.bzlmod"]

# Label-safe ASCII: a path becomes a label and a symlink in the generated BUILD
# file, so anything Bazel cannot name (`:`, `"`, `\\`, controls, non-ASCII) is
# refused at the boundary instead of surfacing as a label error later.
_SAFE = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 !#$%&'()*+,-.;=?@[]^_{}~"

def _bad_segment(segment, windows):
    """Why a path segment is refused, "" when it is fine."""
    if segment in ("", ".", ".."):
        return "empty, `.` or `..` segment"
    for char in segment.elems():
        if char not in _SAFE:
            return "character {} in a segment".format(repr(char))
    if windows:
        if segment[-1] in ". ":
            return "segment ends in `.` or a space"
        if segment.split(".")[0].rstrip(" ").upper() in _DEVICES:
            return "device name segment"
    return ""

def _path_error(path, what, windows, under = "", allow_equal = False):
    """Checks the rules of a manifest path field, "" when it holds.

    `under` demands the path lie below that directory (or equal it, with
    `allow_equal`): a path related to another manifest field must stay inside it.
    """
    if type(path) != "string" or not path:
        return "{}: not a non-empty string".format(what)
    if path.startswith("/"):
        return "{} '{}': leading `/`".format(what, path)
    for segment in path.split("/"):
        why = _bad_segment(segment, windows)
        if why:
            return "{} '{}': {}".format(what, path, why)
    if under and not (path.startswith(under + "/") or (allow_equal and path == under)):
        return "{} '{}': outside '{}'".format(what, path, under)
    return ""

def _under(path, directory):
    return path.startswith(directory + "/")

def _target_error(link, target, content_dir, windows):
    """Checks one link target: relative, and inside `content_dir` once joined onto its directory."""
    if type(target) != "string" or not target:
        return "link '{}': empty or non-string target".format(link)

    # `C:` and `\` forms are absolute on Windows; refuse them whatever the host.
    if target[0] in "/\\" or (len(target) > 1 and target[1] == ":"):
        return "link '{}' has an absolute target '{}'".format(link, target)
    if not _under(link, content_dir):
        return "link '{}' is outside its content_dir '{}'".format(link, content_dir)
    for segment in target.split("/"):
        # Backslash and colon are separators or stream markers on Windows.
        if windows and segment not in ("", ".", "..") and _bad_segment(segment, True):
            return "link '{}' has target '{}': {}".format(link, target, _bad_segment(segment, True))
    base = len(content_dir.split("/"))
    stack = link.split("/")[:-1]
    for segment in target.split("/"):
        if segment in ("", "."):
            continue
        if segment == "..":
            stack = stack[:-1]
            if len(stack) < base:
                return "link '{}' has target '{}' that resolves outside content_dir '{}'".format(link, target, content_dir)
        else:
            stack.append(segment)
    return ""

def _kind_error(value, kind, what):
    """Checks a value against one of: string, int, bool, list, dict, strings (a list of strings)."""
    if kind == "strings":
        if type(value) != "list":
            return "{}: expected a list of strings".format(what)
        for item in value:
            if type(item) != "string":
                return "{}: expected a list of strings".format(what)
        return ""
    if type(value) != kind:
        return "{}: expected {}, got {}".format(what, kind, type(value))
    return ""

def _fields_error(obj, spec, what):
    """Checks the required (`key`) and optional (`key?`) fields of one object."""
    if type(obj) != "dict":
        return "{}: expected an object".format(what)
    for key, kind in spec.items():
        optional = key.endswith("?")
        name = key.rstrip("?")
        if name not in obj:
            if optional:
                continue
            return "{}: missing field '{}'".format(what, name)
        err = _kind_error(obj[name], kind, "{}.{}".format(what, name))
        if err:
            return err
    return ""

_PLATFORM = {
    "architecture": "string",
    "os": "string",
    "variant?": "string",
    "os.features?": "strings",
}

_VENDOR = {"link_modes": "dict", "packages": "list", "launchers": "list"}
_LINK_MODES = {"symlink": "string", "hardlink": "string"}
_VENDOR_PACKAGE = {
    "identifier": "string",
    "pinned_identifier": "string",
    "digest": "string",
    "package_dir": "string",
    "content_dir": "string",
    "entrypoints_dir?": "string",
    "symlinks": "list",
    "hardlinks": "list",
}
_LAUNCHER = {"name": "string", "launcher_path": "string", "record_path": "string"}

# Bounds of one link walk; Linux itself stops at 40 symlink expansions.
_MAX_EXPANSIONS = 40
_MAX_STEPS = 4096

def tag_name_error(name):
    """Why a tag `name` cannot be one directory and repository name, "" when it can.

    The extension uses it as a path before Bazel validates the repository name,
    so `../x` from a non-root module must not reach `mctx.file` or `ocx vendor -o`.
    """
    why = _bad_segment(name, True)
    return "tag name '{}': {}".format(name, why) if why else ""

def _tool_name_error(name, windows, label = "tool"):
    """A tool or entry-point name becomes a file name and a label: one safe segment.

    A reserved name is refused too: a launcher called `BUILD` would turn its
    directory into a package.
    """
    if type(name) != "string":
        return "{} name {}: not a string".format(label, repr(name))
    why = _bad_segment(name, windows)
    if not why and name.lower() in RESERVED_NAMES:
        why = "reserved name (Bazel reads it as a package or workspace marker)"
    return "{} name '{}': {}".format(label, name, why) if why else ""

def _dirname(path):
    return path.rpartition("/")[0]

def _record_error(what, launcher, record):
    """A record sits in the same directory as its launcher; its name is read verbatim."""
    if _dirname(record) != _dirname(launcher):
        return "{}: record '{}' is not in the directory of its launcher '{}'".format(what, record, launcher)
    return ""

def _platform_key(platform):
    """Renders the root `platform` object as a rules_ocx platform key, `os/arch[/variant][+feature,...]`.

    The one place that spells the key; the caller compares it with the `-p` it passed.

    Returns:
        struct(key, error).
    """
    err = _fields_error(platform, _PLATFORM, "platform")
    if err:
        return struct(key = "", error = err)
    parts = [platform["os"], platform["architecture"]] + ([platform["variant"]] if "variant" in platform else [])
    features = platform.get("os.features", [])
    for part in parts + features:
        if not part or "/" in part or "+" in part or "," in part:
            return struct(key = "", error = "platform: '{}' cannot be part of a platform key".format(part))
    key = "/".join(parts)
    return struct(key = key + ("+" + ",".join(features) if features else ""), error = "")

def _links_conflicts(symlinks, hardlinks):
    """Duplicate link paths, a link on a hard-linked file, a link below another link.

    Compared exactly: package content may hold paths that differ only by case
    (terminfo's `E/Eterm` and `e/eterm`).
    """
    files = {}
    for group in hardlinks:
        for path in group.paths:
            files[path] = True
    links = {}
    for link in symlinks:
        if link.path in links:
            return "symlink '{}' is listed twice".format(link.path)
        if link.path in files:
            return "symlink '{}' is also a hard-linked file".format(link.path)
        links[link.path] = True
    for link in symlinks:
        segments = link.path.split("/")
        for n in range(1, len(segments)):
            if "/".join(segments[:n]) in links:
                return "symlink '{}' lies below the symlink '{}'".format(link.path, "/".join(segments[:n]))
    return ""

def _chain_error(symlinks, content_dir):
    """Resolves every link through the declared links; refuses one that leaves `content_dir`.

    `_target_error` reads a target lexically, so `a/b/c -> ../..` followed by
    `e -> a/b/c/../../x` looks inside while the real path climbs out. Here each
    path component that is itself a declared link is replaced by that link's
    target before the walk goes on. A loop, or more expansions than any real
    package needs, is refused.
    """
    links = {link.path: link.target for link in symlinks}
    base = len(content_dir.split("/"))
    for link in symlinks:
        stack = link.path.split("/")[:-1]
        queue = link.target.split("/")
        expansions = 0
        for _ in range(_MAX_STEPS):
            if not queue:
                break
            segment = queue.pop(0)
            if segment in ("", "."):
                continue
            if segment == "..":
                stack = stack[:-1]
                if len(stack) < base:
                    return "symlink '{}' has target '{}' that resolves outside content_dir '{}' through other links".format(link.path, link.target, content_dir)
                continue
            stack.append(segment)
            here = "/".join(stack)
            if here in links:
                expansions += 1
                if expansions > _MAX_EXPANSIONS:
                    return "symlink '{}' (target '{}') runs through too many links or a loop".format(link.path, link.target)
                stack.pop()
                queue = links[here].split("/") + queue
        if queue:
            return "symlink '{}' (target '{}') runs through too many links or a loop".format(link.path, link.target)
    return ""

def _parse_vendor_package(raw, windows):
    """Returns struct(package, error) for one `vendor.packages[]` row."""
    err = _fields_error(raw, _VENDOR_PACKAGE, "vendor package")
    if err:
        return struct(package = None, error = err)
    what = "vendor package " + raw["identifier"]
    content_dir = raw["content_dir"]
    err = _path_error(raw["package_dir"], what + " package_dir", windows)
    err = err or _path_error(content_dir, what + " content_dir", windows, raw["package_dir"])
    if "entrypoints_dir" in raw:
        err = err or _path_error(raw["entrypoints_dir"], what + " entrypoints_dir", windows, raw["package_dir"])
    if err:
        return struct(package = None, error = err)
    symlinks = []
    for entry in raw["symlinks"]:
        err = _fields_error(entry, {"path": "string", "link_target": "string"}, what + " symlink")
        err = err or _path_error(entry["path"], what + " symlink", windows, content_dir)
        err = err or _target_error(entry["path"], entry["link_target"], content_dir, windows)
        if err:
            return struct(package = None, error = err)
        symlinks.append(struct(path = entry["path"], target = entry["link_target"]))
    if windows and symlinks:
        return struct(package = None, error = ("{} lists the symlink '{}' on a Windows platform: Bazel declares " +
                                               "no symlinks on Windows; drop the platform or the package").format(what, symlinks[0].path))
    hardlinks = []
    for entry in raw["hardlinks"]:
        err = _fields_error(entry, {"files": "strings"}, what + " hardlink group")
        if not err and len(entry["files"]) < 2:
            err = what + " hardlink group: fewer than two paths"
        if not err:
            for path in entry["files"]:
                err = err or _path_error(path, what + " hardlink", windows, content_dir)
        if err:
            return struct(package = None, error = err)
        hardlinks.append(struct(paths = entry["files"]))
    err = _links_conflicts(symlinks, hardlinks) or _chain_error(symlinks, content_dir)
    if err:
        return struct(package = None, error = what + ": " + err)
    return struct(package = struct(
        identifier = raw["identifier"],
        package_dir = raw["package_dir"],
        content_dir = content_dir,
        entrypoints_dir = raw.get("entrypoints_dir"),
        symlinks = symlinks,
        hardlinks = hardlinks,
    ), error = "")

def _parse_vendor(raw, windows):
    """Returns struct(vendor, error) for the `vendor` object."""
    err = _fields_error(raw, _VENDOR, "vendor")
    if not err:
        err = _fields_error(raw["link_modes"], _LINK_MODES, "vendor.link_modes")
    if err:
        return struct(vendor = None, error = err)
    packages = []
    for entry in raw["packages"]:
        parsed = _parse_vendor_package(entry, windows)
        if parsed.error:
            return struct(vendor = None, error = parsed.error)
        packages.append(parsed.package)
    launchers = []
    names = {}
    for entry in raw["launchers"]:
        err = _fields_error(entry, _LAUNCHER, "vendor launcher")
        err = err or _tool_name_error(entry.get("name"), windows)
        err = err or _path_error(entry.get("launcher_path"), "launcher_path of " + entry.get("name", ""), windows)
        err = err or _path_error(entry.get("record_path"), "record_path of " + entry.get("name", ""), windows)
        err = err or _record_error("launcher " + entry.get("name", ""), entry.get("launcher_path", ""), entry.get("record_path", ""))
        err = err or ("launcher '{}' is listed twice".format(entry["name"]) if entry["name"] in names else "")
        if err:
            return struct(vendor = None, error = err)
        names[entry["name"]] = True
        launchers.append(struct(name = entry["name"], launcher_path = entry["launcher_path"], record_path = entry["record_path"]))
    return struct(vendor = struct(
        link_modes = struct(symlink = raw["link_modes"]["symlink"], hardlink = raw["link_modes"]["hardlink"]),
        packages = packages,
        launchers = launchers,
    ), error = "")

def _parse_root(raw, windows):
    """Returns struct(digest, index_digest, rows, error) for one `packages[]` row."""
    err = _fields_error(raw, {"identifier": "string", "pinned_identifier": "string", "digest": "string", "resolution": "dict", "closure": "dict"}, "package")
    err = err or _fields_error(raw.get("resolution"), {"chain": "list"}, "package resolution")
    err = err or _fields_error(raw.get("closure"), {"surface": "dict"}, "package closure")
    err = err or _fields_error(raw.get("closure", {}).get("surface"), {"interface": "dict"}, "package closure surface")
    interface = raw.get("closure", {}).get("surface", {}).get("interface", {})
    err = err or _fields_error(interface, {"binaries": "list", "entrypoints": "list"}, "package interface surface")
    if err:
        return struct(digest = "", index_digest = None, rows = [], error = err)
    index_digest = None
    for blob in raw["resolution"]["chain"]:
        err = _fields_error(blob, {"digest": "string", "role": "string"}, "resolution chain entry")
        if err:
            return struct(digest = "", index_digest = None, rows = [], error = err)
        if blob["role"] == "image_index" and index_digest == None:
            index_digest = blob["digest"]
    rows = []
    for kind, field in [("binary", "binaries"), ("entrypoint", "entrypoints")]:
        for entry in interface[field]:
            err = _fields_error(entry, {"name": "string"}, "interface " + field)
            err = err or _tool_name_error(entry.get("name"), windows, "tool" if kind == "binary" else "entry point")
            if err:
                return struct(digest = "", index_digest = None, rows = [], error = err)
            rows.append([entry["name"], kind])
    return struct(digest = raw["digest"], index_digest = index_digest, rows = rows, error = "")

def parse_manifest(text, manifest_only = False):
    """Parses and validates the text of a vendor manifest, schema_version 1 (pure).

    Args:
        text: the JSON text of the manifest.
        manifest_only: the manifest came from `--manifest-only`, which writes no
            `vendor` object; any other run must have one.

    Returns:
        struct(manifest, error). `error` is "" on success; otherwise `manifest`
        is None. `manifest` is struct(schema_version, platform, roots,
        index_digest, rows, vendor) where:

        - `schema_version` is the integer 1; any other value is an error.
        - `platform` is the rules_ocx platform key rendered from the root
          `platform` object (`architecture`, `os`, `variant`, `os.features`) by
          one helper; the caller compares it with the requested `-p`.
        - `roots` is the list of `packages[].digest` strings.
        - `index_digest` is the `digest` of the first root's `resolution.chain`
          entry with `role == "image_index"`, None when it has none.
        - `rows` is the list of `[name, kind]` pairs (kind `binary` or
          `entrypoint`) read from `closure.surface.interface.binaries` and
          `closure.surface.interface.entrypoints` of every root.
        - `vendor` is struct(link_modes, packages, launchers) of the `vendor`
          object (`packages[]` with `package_dir`, `content_dir`,
          `entrypoints_dir`, `symlinks`, `hardlinks`), None in a manifest-only run.
    """
    raw = json.decode(text, default = None)
    if type(raw) != "dict":
        return struct(manifest = None, error = "not a JSON object")
    version = raw.get("schema_version")
    if type(version) != "int":
        return struct(manifest = None, error = "no integer schema_version")
    if version != 1:
        return struct(manifest = None, error = "unsupported vendor manifest schema_version {}: this rules_ocx reads 1 — pin an ocx and rules_ocx pair that agree".format(version))
    err = _fields_error(raw, {"platform": "dict", "packages": "list"}, "manifest")
    if err:
        return struct(manifest = None, error = err)
    platform = _platform_key(raw["platform"])
    if platform.error:
        return struct(manifest = None, error = platform.error)
    windows = platform.key.startswith("windows/")
    roots = []
    rows = []
    index_digest = None
    for entry in raw["packages"]:
        root = _parse_root(entry, windows)
        if root.error:
            return struct(manifest = None, error = root.error)
        roots.append(root.digest)
        rows += root.rows
        if len(roots) == 1:
            index_digest = root.index_digest
    vendor = None
    if "vendor" in raw:
        parsed = _parse_vendor(raw["vendor"], windows)
        if parsed.error:
            return struct(manifest = None, error = parsed.error)
        vendor = parsed.vendor
    elif not manifest_only:
        return struct(manifest = None, error = "no `vendor` object although the run was not --manifest-only")
    return struct(manifest = struct(
        schema_version = version,
        platform = platform.key,
        roots = roots,
        index_digest = index_digest,
        rows = rows,
        vendor = vendor,
    ), error = "")

def read_manifest(rctx, path, manifest_only = False):
    """Reads a vendor manifest in a repository rule and fail()s on any error.

    Args:
        rctx: repository_ctx.
        path: path of the manifest file.
        manifest_only: see parse_manifest().

    Returns:
        the `manifest` struct of parse_manifest().
    """
    result = parse_manifest(rctx.read(path), manifest_only)
    if result.error:
        fail("rules_ocx: {}: {}".format(path, result.error))
    return result.manifest
