# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Module-extension facts: what `ocx` reported at resolution, cached in the lockfile.

One fact per declaration, of every kind (`project`, `pinned`, `index`, `tag`).
A fact is a hit only when every field that decided it still equals the
declaration's, byte for byte, and, for a declaration of kind `tag`, only when
`RULES_OCX_UPDATE` does not name it; the key's `hash()` only spreads keys and is
never identity. Values carry `"v": 3` and are plain JSON, so a newer rules_ocx
can read or discard what an older one wrote: a value of another version, or one
whose pins are not bare platform manifest digests, is a miss. The recorded pins
are what makes a `tag` or `index` declaration reproducible.
"""

load(":manifest.bzl", "is_sha256")
load(":repo_utils.bzl", "OCX_ENV_CLASSES", "policy_exports")

visibility(["//ocx", "//ocx/tests"])

_VERSION = 3
_KINDS = ["project", "pinned", "index", "tag"]
_SHA256_PREFIX = "sha256:"
_MAX_DIRS = 100000

def fact_key(tag):
    """The facts key of one declaration.

    Args:
        tag: struct(kind = "project"|"pinned"|"index"|"tag", name, ...).

    Returns:
        `project|<name>` or `package|<name>`: neither the identifier nor the lock
        is in the key, so an edit to either is a miss on the same entry.
    """
    if tag.kind == "project":
        return "project|{}".format(tag.name)
    return "package|{}".format(tag.name)

def update_names(value):
    """The hub names `RULES_OCX_UPDATE` selects (pure).

    Args:
        value: the variable's text, or None when it is unset.

    Returns:
        list of names: the comma-separated parts, stripped, empties dropped.
    """
    if not value:
        return []
    return [n.strip() for n in value.split(",") if n.strip()]

def _inputs(tag):
    """The fields of the tag a fact answers; compared exactly.

    The key covers the lock text, not `ocx.toml`, `config`, `no_config`, the
    policy or the ocx version, and `ocx.toml` is read only on a miss. The set
    repository watches `ocx.toml` and `ocx.lock`: a toml edit without `ocx lock`
    keeps the fact a hit at resolution and fails at the set fetch (`ocx vendor`
    exits 65, `lock_stale`, "run `ocx lock`"). Signatures are verified at every
    set fetch, so a fact computed under `allow_unverified` decides only tool
    names, never what is verified.
    """
    return {
        "bindings": list(tag.bindings),
        "groups": list(tag.groups),
        "identifier": tag.identifier,
        "kind": tag.kind,
        "lock": tag.lock,
        "name": tag.name,
        "platforms": list(tag.platforms),
    }

def _plain_path(path):
    """Whether a snapshot path is a plain relative path: no `..`, empty segment, `\\` or drive."""
    if type(path) != "string" or not path or path.startswith("/") or "\\" in path:
        return False
    segments = path.split("/")
    if segments[0][1:2] == ":":
        return False
    return not any([s == "" or s == ".." for s in segments])

def _is_digest(pin):
    return type(pin) == "string" and pin.startswith(_SHA256_PREFIX) and is_sha256(pin[len(_SHA256_PREFIX):])

def _is_snapshot_file(row):
    return type(row) == "list" and len(row) == 3 and _plain_path(row[0]) and type(row[1]) == "int" and type(row[2]) == "int"

def declaration_kind(tag):
    """Classifies one declaration (pure).

    Order: `ocx.project` is `project`; an `ocx.package` whose identifier ends
    in `@sha256:<64 lowercase hex>` is `pinned`; one with an `index` is
    `index`; any other is `tag`.

    Args:
        tag: struct(kind = "project"|"package", name, identifier, index), with
            `index` "" when the declaration gives none.

    Returns:
        struct(kind, error). `error` is "" or the identifier-start error
        (`rules_ocx: '<name>': the identifier '<identifier>' must start with a letter or digit`)
        for an identifier whose first character is not `A-Za-z0-9`.
    """
    if tag.kind == "project":
        return struct(kind = "project", error = "")
    if not tag.identifier or tag.identifier[0] not in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789":
        return struct(kind = "", error = "rules_ocx: '{}': the identifier '{}' must start with a letter or digit".format(tag.name, tag.identifier))
    parts = tag.identifier.rsplit("@" + _SHA256_PREFIX, 1)
    if len(parts) == 2 and is_sha256(parts[1]):
        return struct(kind = "pinned", error = "")
    return struct(kind = "index" if tag.index else "tag", error = "")

def fact_value(tag, kind, tools, pins = {}, snapshot_files = None):
    """The JSON text stored for a declaration, `"v": 3`.

    Args:
        tag: as in fact_key(); `tag.kind` is the declaration kind.
        kind: the declaration kind, `project`, `pinned`, `index` or `tag`.
        tools: dict platform -> list of [name, kind], one key per platform.
        pins: dict platform -> bare platform manifest digest (never an image index).
        snapshot_files: for kind `index`, [[path, length, hash], ...] of every file of the snapshot.

    Returns:
        JSON string.
    """
    value = _inputs(tag)
    value.update({
        "kind": kind,
        "pins": dict(pins),
        # The manifest's schema_version, apart from `v` (the fact's own).
        "schema_version": 1,
        "tools": tools,
        "v": _VERSION,
    })
    if kind == "index":
        value["snapshot"] = {"files": list(snapshot_files or [])}
    return json.encode(value)

def fact_decode(stored):
    """Decodes a stored v3 fact.

    A value that is not valid JSON, or not a JSON object, is a miss.

    Args:
        stored: the string from the lockfile.

    Returns:
        the decoded dict, or None on a miss: `v` is not 3, a field is missing
        or mistyped, a pin is not a `sha256:<64 lowercase hex>` digest (or is
        missing for a platform of a kind other than `project`), or a snapshot
        path breaks the path rules.
    """

    # `default` turns invalid JSON into None, so a truncated fact is a miss.
    value = json.decode(stored, default = None) if type(stored) == "string" else None
    if type(value) != "dict":
        return None
    if value.get("v") != _VERSION or value.get("kind") not in _KINDS:
        return None
    for field, kind in [("tools", "dict"), ("platforms", "list"), ("pins", "dict")]:
        if type(value.get(field)) != kind:
            return None
    pins = value["pins"]
    if not all([_is_digest(pin) for pin in pins.values()]):
        return None
    if value["kind"] != "project" and not all([p in pins for p in value["platforms"]]):
        return None
    if value["kind"] == "index":
        snapshot = value.get("snapshot")
        if type(snapshot) != "dict" or type(snapshot.get("files")) != "list":
            return None
        if not all([_is_snapshot_file(row) for row in snapshot["files"]]):
            return None
    return value

def fact_hit(tag, stored, update_names = []):
    """Whether a stored fact still answers this declaration; any difference is a miss.

    Args:
        tag: as in fact_key(), plus `snapshot_files` (what index_inputs() read
            now) for kind `index`.
        stored: the string from the lockfile, or None.
        update_names: the hub names `RULES_OCX_UPDATE` selects; one that names
            a declaration of kind `tag` forces a miss.

    Returns:
        bool.
    """
    if tag.kind == "tag" and tag.name in update_names:
        return False
    value = fact_decode(stored)
    if value == None:
        return False
    if not all([value.get(k) == v for k, v in _inputs(tag).items()]):
        return False
    return tag.kind != "index" or value["snapshot"]["files"] == [list(row) for row in tag.snapshot_files or []]

def manifest_env(home, config, no_config, allow_unverified, allow_yanked, trusted_root):
    """The environment of one `ocx vendor --manifest-only` run.

    Built from the arguments alone, with no getenv and no watch: the pinned
    rows of OCX_ENV_CLASSES, the explicit policy rows, the tag's `config` and
    `no_config` in their attr form, and a fresh OCX_HOME. Everything else
    (HOME, Docker config, an exported OCX_INSECURE_REGISTRIES, ...) reaches
    ocx because `module_ctx.execute` inherits the process environment.

    Args:
        home: path of the fresh scratch OCX_HOME.
        config: absolute path of the tag's `config` file, or "".
        no_config: the tag's `no_config`.
        allow_unverified: resolved ocx.policy() `allow_unverified`.
        allow_yanked: resolved ocx.policy() `allow_yanked`.
        trusted_root: absolute path of the policy's `sigstore_trusted_root`, or "".

    Returns:
        environment dict.
    """
    env = {"OCX_HOME": home}
    for key, row in OCX_ENV_CLASSES.items():
        if row.cls == "pinned":
            env[key] = row.value
    if no_config:
        # OCX_NO_CONFIG alone does not prune an inherited OCX_CONFIG.
        for key, row in OCX_ENV_CLASSES.items():
            if row.hermetic:
                env[key] = ""
        env["OCX_NO_CONFIG"] = "1"
    if config:
        env["OCX_CONFIG"] = config
    if trusted_root:
        env["OCX_SIGSTORE_TRUSTED_ROOT"] = trusted_root
    env.update(policy_exports(allow_unverified, allow_yanked))
    return env

def snapshot_inputs(name, list_dir, read):
    """The snapshot inputs of a fact of kind `index`: every file of the `--index` directory (pure).

    Args:
        name: the declaration name, for the message.
        list_dir: function relative dir ("" is the root) -> list of struct(name, is_dir).
        read: function relative file path -> the file text.

    Returns:
        struct(files, error). `files` is [[path, length, hash], ...] sorted by
        path; `error` is "" or the unsafe-path error (`rules_ocx: '<name>': the
        index snapshot holds the path '<path>', which is not a plain relative
        path`) for a path with
        `..`, an empty segment, a backslash or a drive letter, or a message when
        the walk exceeds its directory bound.
    """
    files = []
    pending = [""]
    for _ in range(_MAX_DIRS):
        if not pending:
            break
        rel = pending.pop()
        for entry in list_dir(rel):
            path = rel + "/" + entry.name if rel else entry.name
            if not _plain_path(path):
                return struct(files = [], error = "rules_ocx: '{}': the index snapshot holds the path '{}', which is not a plain relative path".format(name, path))
            if entry.is_dir:
                pending.append(path)
            else:
                text = read(path)
                files.append([path, len(text), hash(text)])
    if pending:
        return struct(files = [], error = "rules_ocx: '{}': the index snapshot holds more than {} directories".format(name, _MAX_DIRS))
    return struct(files = sorted(files), error = "")

def same_index_check(name, manifests):
    """Step 8: every platform's root came from one image index (pure).

    Args:
        name: the declaration name.
        manifests: one parse_manifest() manifest per platform; `roots` holds
            the root digests and `index_digest` the first root's image index.

    Returns:
        "" when all roots share one `index_digest` or none has one, else the
        root-count error for a manifest without exactly one root, else the
        moved-tag error
        (`rules_ocx: the tag of '<name>' moved while it was resolved; run the update again`).
    """
    digests = {}
    for manifest in manifests:
        found = root_digest(name, manifest)
        if found.error:
            return found.error
        if manifest.index_digest:
            digests[manifest.index_digest] = True
    if len(digests) > 1:
        return "rules_ocx: the tag of '{}' moved while it was resolved; run the update again".format(name)
    return ""

def resolve_args(kind, args):
    """The extension's resolve argv from `vendor_args(...).args` (pure).

    Args:
        kind: the declaration kind.
        args: the argv after the binary, starting `--format json`.

    Returns:
        `args` with `--remote` right after `--format json` for kind `tag`
        only, and `--manifest-only` appended.
    """
    if kind == "tag":
        return args[:2] + ["--remote"] + args[2:] + ["--manifest-only"]
    return args + ["--manifest-only"]

def root_digest(name, manifest):
    """The one root of a package resolve (pure).

    Args:
        name: the declaration name.
        manifest: a parse_manifest() manifest.

    Returns:
        struct(digest, error); `error` is the root-count error unless the
        manifest has exactly one root.
    """
    if len(manifest.roots) == 1:
        return struct(digest = manifest.roots[0], error = "")
    return struct(digest = "", error = "rules_ocx: '{}': ocx package vendor reported {} roots; a package needs exactly one".format(name, len(manifest.roots)))

def pinned_identifier(identifier, pin):
    """The identifier a set vendors: `<registry/repo>@<pin>` (pure).

    Args:
        identifier: the declared identifier.
        pin: the platform manifest digest.

    Returns:
        the identifier without its tag and digest, plus `@<pin>`.
    """
    bare = identifier.split("@")[0]

    # A `:` before the last `/` is a registry port, not a tag.
    head, sep, last = bare.rpartition("/")
    return head + sep + last.split(":")[0] + "@" + pin

def result_lines(name, kind, stored, value, update_names):
    """The result lines of one declaration, text after `rules_ocx: ` included (pure).

    Args:
        name: the declaration name.
        kind: the declaration kind.
        stored: the lockfile's string for the key, or None.
        value: the text now recorded.
        update_names: the hub names `RULES_OCX_UPDATE` selects.

    Returns:
        list of lines: one per platform whose pin moved (kinds `tag`, `pinned`,
        `index`), `tools recomputed` (kind `project`), `resolved again` (a
        replaced v1 fact), or `unchanged` for a name the switch selects; none
        for a first resolve.
    """

    old = json.decode(stored, default = None) if type(stored) == "string" else None
    if type(old) != "dict":
        return []
    if old.get("v") in [1, 2]:
        return ["rules_ocx: {}: resolved again (the stored fact was from an older rules_ocx)".format(name)]
    old = fact_decode(stored)
    new = fact_decode(value)
    if old == None or new == None:
        return []
    if old == new:
        return ["rules_ocx: {}: unchanged".format(name)] if name in update_names else []
    if kind == "project":
        return ["rules_ocx: {}: tools recomputed from the new ocx.lock".format(name)]
    return [
        "rules_ocx: {} {}: {} -> {}".format(name, platform, old["pins"][platform], pin)
        for platform, pin in sorted(new["pins"].items())
        if platform in old["pins"] and old["pins"][platform] != pin
    ]

def w1_line(raw):
    """W1: the warning for a set `RULES_OCX_UPDATE`, or "" when it names nothing (pure).

    Args:
        raw: the variable's text, or None when it is unset.

    Returns:
        the line, text after `rules_ocx: ` included.
    """
    if not update_names(raw):
        return ""
    return "rules_ocx: RULES_OCX_UPDATE={} is set; those tag declarations resolve again on every evaluation while it is set".format(raw)
