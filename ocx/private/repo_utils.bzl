# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Shared plumbing for repository rules that shell out to the ocx CLI.

Everything that can be a pure function of plain values (the env table, the
policy reducer, config-path derivation) is one, so tests/ can cover it without
a repository_ctx.
"""

visibility(["//ocx", "//ocx/tests"])

def _env(cls, attr = "", path = False, value = "", hermetic = False, path_list = False):
    """One row of OCX_ENV_CLASSES.

    Args:
        cls: "site" (ambient, forwarded verbatim) | "translucent" (ambient,
            overridable by `attr`) | "explicit" (never ambient — only ever
            set from a resolved ocx.policy() attr) | "pinned" (fixed `value`
            on every invocation, never read from the ambient environment).
        attr: the CONFIG_ATTRS/POLICY_ATTRS name that overrides this key, if any.
        path: whether the row is a filesystem path — only a "translucent" row
            may set this, and it is what tells make_ocx_env() to ctx.watch() it.
        value: the fixed value of a "pinned" row.
        hermetic: whether no_config blanks this key when its ambient value
            would otherwise survive.
        path_list: whether the row holds a list of paths separated like `PATH`
            (`:` on Unix, `;` on Windows), each entry checked and watched — only
            a `path` row may set this.

    Returns:
        struct(cls, attr, path, value, hermetic, path_list).
    """
    return struct(cls = cls, attr = attr, path = path, value = value, hermetic = hermetic, path_list = path_list)

# The classified env-var table: every OCX_* key any repository rule
# here ever sets or forwards, one row each, in insertion order. make_ocx_env()
# reads it, so a new ocx variable is one row plus its class.
#
# OCX_HOME is absent: it is always a directory inside the repository being
# fetched, never forwarded.
OCX_ENV_CLASSES = {
    # site: forwarded verbatim from the ambient environment. getenv() is what
    # registers them with Bazel, so changing one invalidates the fetched repos.
    # OCX_AUTH_<REGISTRY>_* cannot be enumerated here — document `bazel fetch
    # --force` after credential changes.
    "OCX_MIRRORS": _env("site"),
    "OCX_INSECURE_REGISTRIES": _env("site"),
    "OCX_OFFLINE": _env("site"),
    "OCX_FROZEN": _env("site"),
    "OCX_REMOTE": _env("site"),
    "OCX_JOBS": _env("site"),
    "OCX_INDEX": _env("site"),
    "OCX_DEFAULT_REGISTRY": _env("site"),
    "OCX_MANAGED_CONFIG": _env("site"),
    # Extra TLS roots (a PEM path, or the PEM text) for every registry,
    # index, Sigstore and TUF client — a corporate proxy CA. Outranks every
    # config.toml tier unless the system config locks its `extra_ca_certs` pair. Opaque rather than a watched `path` row: a root decides
    # whether a fetch connects, never which bytes it gets (digests do), so an
    # edit has nothing to invalidate.
    "OCX_EXTRA_CA_CERTS": _env("site"),
    # Whether `ocx vendor` bakes the site's patches into the tree. A flag wins
    # over it, so the `patches` attr decides first; `auto` leaves it to this
    # value. Forwarded through getenv, so a changed value fetches again.
    "OCX_VENDOR_PATCHES": _env("site"),
    # translucent: ambient value forwarded, but a rule attr overrides it and
    # no_config blanks the hermetic ones.
    "OCX_CONFIG": _env("translucent", attr = "config", path = True, hermetic = True, path_list = True),
    "OCX_NO_CONFIG": _env("translucent", attr = "no_config"),
    # explicit: the build's weakening posture — never read from the ambient
    # environment (an inherited OCX_NO_VERIFY/OCX_ALLOW_YANKED must not
    # silently weaken a build), only ever set from a resolved ocx.policy() tag.
    "OCX_NO_VERIFY": _env("explicit", attr = "allow_unverified"),
    "OCX_ALLOW_YANKED": _env("explicit", attr = "allow_yanked"),
    # pinned: a fixed value on every invocation. --quiet drops the stdout report,
    # and the one report rules_ocx reads from stdout is `ocx version` (the local
    # binary check); errors reach stderr either way, and the manifest is a file.
    # OCX_PROJECT is a path, and empty is its documented "unset"; a boolean
    # spelled "0" or "1" shadows an ambient value with a spelling every boolean accepts.
    "OCX_PROJECT": _env("pinned", value = ""),
    "OCX_QUIET": _env("pinned", value = "0"),
    "OCX_NO_PROJECT": _env("pinned", value = "1"),
    "OCX_NO_CONFIG_REFRESH": _env("pinned", value = "1"),
}

def _rows(cls):
    """The env keys of one OCX_ENV_CLASSES class, in table order.

    Args:
        cls: the class name ("site", "translucent", "explicit", "pinned").

    Returns:
        list of env var names.
    """
    return [key for key, row in OCX_ENV_CLASSES.items() if row.cls == cls]

# Every ocx command resolves its whole configuration before it does anything
# (Context::try_init), so a refused setting surfaces as 65/74/78 from *any*
# call — including the ones whose call-site hint names a single cause. These
# tails keep those overrides honest; the default hints below spell the same
# causes inline.
#
# An extra CA *file* holding no certificate is 65 (unreadable: 74); inline PEM
# text that is not one is 78.
CA_FILE_TAIL = ("; if the error above names a CA file instead, it holds no valid " +
                "certificate — fix OCX_EXTRA_CA_CERTS or extra_ca_certs")

# A registry host resolving to a private/loopback/metadata address is refused
# with 78 (the fix is a trusted_hosts entry); a refused ocx.toml or config.toml
# value is 78 too.
CONFIG_TAIL = ("; if the error above names a setting instead, ocx refused it — a registry " +
               "host resolving to a private address (allow it in " +
               "[registries.\"<ns>\"].trusted_hosts), or a config.toml / ocx.toml value")

# `ocx.policy(allow_unverified = True)` sets OCX_NO_VERIFY, which skips verification for
# every package of the build, so a hint offers it only in the clause naming the one cause
# it answers (a log that refuses its key, 69; a missing signature, 79), never for an OS
# refusal, a signer mismatch (77) or a missing reference (79), where a safer action exists.
# A system config requiring signatures refuses it (81); a failed signature (65) never gets it.
UNVERIFIED_ROUTE = ("as a last resort, ocx.policy(allow_unverified = True) in MODULE.bazel " +
                    "accepts unverified content for every package of the build (a system " +
                    "config that requires signatures refuses it with exit 81)")

# One entry per exit code a repository rule can reach: `vendor`, `package
# vendor`, each also with --manifest-only, and `ocx version`. 83 to 87 are
# retired numbers (`ocx_exit::RETIRED`), 88 is raised only by --check, which no
# rule runs, and 1 is the unclassified failure: none has an entry.
SYSEXIT_HINTS = {
    # Argv: an identifier or platform that does not parse, a group or binding the
    # declaration names that ocx.toml does not hold, or a flag a newer ocx removed.
    # A Sigstore `rekor_url` ocx refuses is 64 as well (`invalid_endpoint_url`).
    64: ("usage error — ocx refused the command line or an endpoint URL: a package identifier or " +
         "platform that does not parse (an uppercase repository, an unknown os or " +
         "architecture), a group or binding that ocx.toml does not declare or no selected " +
         "group holds, or a `rekor_url` in a `[sigstore.\"<host>\"]` table that is not https " +
         "(http only on loopback), embeds credentials or names a private address; check the " +
         "declaration in MODULE.bazel and that table. If ocx names a flag as removed, the ocx " +
         "in use is newer than this rules_ocx knows: use the ocx this rules_ocx pins " +
         "(ocx.download(version = '…')) or upgrade rules_ocx"),
    # A package layer refused at extraction (a path escaping its root, a symlink
    # ladder, a hard link out) is 65: the artifact is hostile or corrupt, so it
    # never clears on retry.
    65: ("data error — an input ocx refused: a lockfile out of date with ocx.toml ('ocx lock', then " +
         "commit); a yanked release (ocx.policy(allow_yanked = True) accepts one); content that " +
         "does not hash to its digest (retry, or check the registry); a package layer or link " +
         "ocx refused to vendor (it escapes its package — a hostile or corrupt artifact, report " +
         "it to the publisher); a signature that does not verify, or a certificate chain that " +
         "does not verify against the trust root (do not use the package: report it to the " +
         "publisher, or check that the trusted root and `[[trust.policy]]` of the config are " +
         "the ones its signer uses)" + CA_FILE_TAIL),
    # A TLS certificate refusal, a registry or index error a rerun does not
    # change, and a transparency log that refuses to serve its public key (a
    # refused certificate or a 4xx answer) are 69. A host that does not
    # resolve, a dropped connection and a transparency log that does not
    # answer are 75.
    69: ("unavailable — a service answered in a way a rerun does not change: a registry or index " +
         "error that is not transient, a TLS certificate ocx refused (behind an intercepting " +
         "proxy, export OCX_EXTRA_CA_CERTS or set extra_ca_certs in config.toml), or the " +
         "transparency log refuses to serve its public key (a refused certificate or a 4xx " +
         "answer: check the log's URL and certificate); check network, OCX_MIRRORS, and the " +
         "index; for a log that refuses to serve its key, " + UNVERIFIED_ROUTE),
    74: ("io error — a local read or write failed (disk full, or a denied filesystem " +
         "operation); check disk space and permissions on Bazel's output base, and that every " +
         "file the configuration names is readable: an OCX_EXTRA_CA_CERTS / extra_ca_certs " +
         "bundle, a trusted root, a signing key, a file:// secret reference"),
    75: ("transient failure — a timeout, a host that did not resolve, a dropped connection, a " +
         "throttled or overloaded registry (408, 429, 502, 503, 504), an incomplete download, " +
         "or a transparency log or trust root fetch that did not answer; rules_ocx retried " +
         "twice — retry, or route through OCX_MIRRORS"),
    # A registry 403 and a proxy 407 are 80, never 77.
    77: ("permission denied — the operating system refused access to a file or directory (check " +
         "permissions on Bazel's output base), or the signature check refused the signer: its " +
         "certificate identity or issuer, or the index publishers; correct the identity or " +
         "issuer the `[[trust.policy]]` (or the index's publishers) expects, or do not use the " +
         "package"),
    78: ("configuration error — ocx refused a setting or document: ocx.lock missing ('ocx lock'), " +
         "of a version this ocx does not understand, or an ocx.toml that is not valid; a " +
         "platform with no build in ocx.lock ('ocx update', or drop it from the platforms " +
         "list); a required managed config never synced ('ocx config update'; no_config = " +
         "True / OCX_NO_CONFIG=1 opts out of the tier); a Sigstore trust root or trust policy " +
         "ocx cannot load (a `[sigstore.\"<host>\"]` table or `[[trust.policy]]` in a config.toml); an OCX_*, RUST_LOG or " +
         "OCX_LOG_* variable with an invalid or retired value (ocx names it: fix or unset it " +
         "in the environment Bazel runs in); a registry user variable without its token " +
         "(OCX_AUTH_<registry>_USER needs OCX_AUTH_<registry>_TOKEN, or set " +
         "OCX_AUTH_<registry>_TYPE=anonymous)" + CONFIG_TAIL),
    79: ("not found — the reference does not exist (check the name and tag, and that the " +
         "registry's index lists it), or the tag exists but has no build for the requested " +
         "platform — drop it from the platforms list; or a file named explicitly (the " +
         "project's ocx.toml, config, a blob dir) does not exist; or the package has no " +
         "signature a trust policy requires (a registry with neither the OCI Referrers API nor " +
         "a referrers fallback tag reads as unsigned): ask the publisher to sign it, or use a " +
         "registry that serves referrers; for a missing signature, " + UNVERIFIED_ROUTE),
    80: ("authentication failed — the registry rejected the credentials for this reference (401 " +
         "or 403), a proxy refused the tunnel (407), or a credential helper failed; run " +
         "'ocx login <registry>', or fix the OCX_AUTH_<registry>_* variables, the proxy " +
         "credentials or the credential helper"),
    81: ("blocked by policy — a local policy refused the operation: offline or frozen mode " +
         "(OCX_OFFLINE, OCX_FROZEN, or an `index` declaration, which vendors frozen), an index " +
         "catalog past its validity window, a registry that requires index-declared " +
         "publishers where the package declares none, a config document or patch rule set " +
         "that needs a signature from a signer a policy allows and has none (sign the document " +
         "or add a `[[trust.policy]]` that covers it; ocx.policy(allow_unverified = True) does " +
         "not apply to a document), or ocx.policy(allow_unverified = True) where the system " +
         "config requires signatures for the registry (only an operator can lift that)"),
    82: ("unsupported — this ocx cannot do what the configuration asks, and retrying does not " +
         "help: a signing key backend ocx does not implement, or an index publisher entry, " +
         "config document or patch rule that needs a newer ocx; point the trust " +
         "configuration at a backend ocx implements, or upgrade ocx " +
         "(ocx.download(version = '…') or rules_ocx)"),
}

# Extra attempts granted to a sysexit 75 even when the caller asked for none.
_TRANSIENT_RETRIES = 2

# The one sysexit another attempt can change: 75, ocx's own "transient, retry
# me" (an error document's `retryable` is true only for kind temp_fail).
# Everything else is settled on the first answer — a typo'd reference (79),
# expired credentials (80) or a policy block (81) would burn three registry
# round-trips plus backoff, multiplied by the platform count on a hub.
_RETRYABLE = [75]

# ocx's BooleanString set, case-insensitive.
_TRUTHY = ["1", "y", "yes", "on", "true"]

# Windows drive letters, for is_absolute_path — Bazel's Starlark has no
# per-character alpha predicate.
_DRIVE_LETTERS = "abcdefghijklmnopqrstuvwxyz"

def truthy(value):
    """Whether an ocx-style boolean string env value is true.

    Mirrors ocx's `BooleanString` set, case-insensitively; `None` (unset) is
    false, as is an empty one. An unrecognized value is false here and is
    refused by ocx itself with exit 78 (`invalid_env`) on the invocation that
    carries it, so this path never decides the outcome.

    Args:
        value: string env value, or None.

    Returns:
        bool.
    """
    return value != None and value.lower() in _TRUTHY

def is_absolute_path(path, is_windows):
    """Whether `path` is absolute for the given host.

    POSIX: a leading `/`. Windows: two leading separators (`\\\\server\\share`
    or its forward-slash spelling `//server/share`, both UNC), or a drive
    letter followed by `:` and a slash or backslash — a single leading
    backslash alone is drive-relative, not absolute. Pure function of plain
    values, so tests can cover it without a repository_ctx.

    Closes only the relative-path case: `repository_ctx.watch()` also
    rejects the broader class "path under the working directory", which this
    predicate does not detect — an absolute path inside the workspace still
    fails that check, which is why make_ocx_env never watches the scratch
    OCX_HOME.

    Args:
        path: path string to test.
        is_windows: host flag.

    Returns:
        bool.
    """
    if not is_windows:
        return path.startswith("/")
    if path.startswith("\\\\") or path.startswith("//"):
        return True
    return (len(path) > 2 and path[1] == ":" and path[2] in "/\\" and
            path[0].lower() in _DRIVE_LETTERS)

def config_home_env(is_windows, is_macos, no_config):
    """The env vars `ambient_config_paths()` reads for this host and mode.

    A `ctx.getenv` is a cache-key input: reading a variable the paths never
    use makes a client with another value miss the remote repo contents cache
    and report a vendored repository as out of date. So the read set is
    exactly the one `ambient_config_paths()` consults — nothing more.

    Args:
        is_windows: host flag.
        is_macos: host flag.
        no_config: the user tier is dropped, so only the system tier's variable is read.

    Returns:
        list of env var names.
    """
    if is_windows:
        return ["ProgramFiles"] + ([] if no_config else ["APPDATA"])
    if no_config:
        return []
    return ["HOME"] if is_macos else ["XDG_CONFIG_HOME", "HOME"]

def ambient_config_paths(is_windows, is_macos, env, no_config = False):
    """The host config files ocx would load, in ocx precedence order.

    Bazel cannot invalidate on a file it never reads, so the repository rules
    watch every tier — including the ones that do not exist yet, since
    `repository_ctx.watch()` registers absence too and creating the file
    refetches. Pure function of plain values so tests can cover it.

    The `$OCX_HOME` tier is not here: the fetch runs use a scratch OCX_HOME.

    Args:
        is_windows: host flag.
        is_macos: host flag (different user-config directory).
        env: {var: value} for the variables `config_home_env()` names; "" when unset.
        no_config: OCX_NO_CONFIG=1 — ocx then loads only the system tier
            (its locked sections still apply) and skips the user tier.

    Returns:
        list of absolute path strings, lowest precedence first.
    """
    sep = "\\" if is_windows else "/"
    if is_windows:
        # ocx: %ProgramFiles%\ocx\config.toml; unset, empty or POSIX-absolute
        # falls back to the default install path.
        program_files = env.get("ProgramFiles", "")
        if not program_files or program_files.startswith("/"):
            program_files = "C:\\Program Files"
        paths = [sep.join([program_files, "ocx", "config.toml"])]
    else:
        paths = ["/etc/ocx/config.toml"]
    if no_config:
        return paths

    config_home = ""
    if is_windows:
        config_home = env.get("APPDATA", "")
    elif is_macos:
        base = env.get("HOME", "")
        config_home = base + "/Library/Application Support" if base else ""
    else:
        # A relative XDG_CONFIG_HOME is ignored, per the XDG spec and dirs-rs.
        xdg = env.get("XDG_CONFIG_HOME", "")
        if xdg.startswith("/"):
            config_home = xdg
        else:
            base = env.get("HOME", "")
            config_home = base + "/.config" if base else ""
    if config_home:
        paths.append(sep.join([config_home, "ocx", "config.toml"]))

    return paths

# The `patches` attr of the ocx.project and ocx.package tags, declared once.
PATCHES_TAG_ATTR = attr.string(
    default = "auto",
    values = ["auto", "on", "off"],
    doc = "Whether the vendored tree carries the site's patches (the ones `ocx exec` " +
          "would apply). `auto`: the environment decides, through `OCX_VENDOR_PATCHES`. " +
          "`on`: always. `off`: never. `on` and `off` need an ocx that has " +
          "`--vendor-patches`. The tool names of a fact never depend on it.",
)

# The attr schema make_ocx_env() reads off ctx.attr.
# Declared once, next to the functions that consume it: a rule splatting this
# into its `attrs` is the contract, so the two cannot drift apart. Stardoc
# sorts attributes alphabetically, so splatting changes no rendered doc.
CONFIG_ATTRS = {
    "patches": attr.string(
        default = "auto",
        values = ["auto", "on", "off"],
        doc = "Whether the vendored tree carries the site's patches (the ones `ocx exec` " +
              "would apply). `auto`: the environment decides, through `OCX_VENDOR_PATCHES`. " +
              "`on`: always, with `--vendor-patches`. `off`: never, with `--no-vendor-patches`. " +
              "`on` and `off` need an ocx that has the flag. Patches come from the managed " +
              "config the rule syncs into its scratch home and from the config files. " +
              "`no_config` drops the managed, user and home tiers; a `[patches]` section " +
              "the system config locks, and the `config` file, still apply.",
    ),
    "config": attr.label(
        allow_single_file = True,
        doc = "An ocx site config.toml (mirrors, registries) layered over the " +
              "host's discovered config — not the project ocx.toml. Sets OCX_CONFIG for " +
              "every invocation, overriding an ambient one, and the file is watched. " +
              "A `[sigstore.\"<host>\"]` table in it pins a Sigstore trusted root, and a " +
              "`[[trust.policy]]` in it verifies the fetches of the packages its scope " +
              "covers, which is where a build that relies on a policy puts it. Bazel watches this file and " +
              "nothing it points at, so prefer the inline forms `trusted_root_json`, " +
              "`extra_ca_certs_pem` and `key_pem` over their path forms. " +
              "The path may not contain the OCX_CONFIG list separator (`:`, `;` on Windows), " +
              "and an ambient OCX_CONFIG entry is split on it without quote handling. " +
              "Combine with no_config for a hermetic configuration.",
    ),
    "no_config": attr.bool(
        default = False,
        doc = "Drop the host's discovered config tiers (the user config, " +
              "$OCX_HOME/config.toml) and the managed-config snapshot, together with any " +
              "`[[trust.policy]]` or `signatures` setting they carry — sets OCX_NO_CONFIG=1, " +
              "and blanks an ambient OCX_CONFIG, which OCX_NO_CONFIG alone does not " +
              "prune. The system config is still loaded, so the sections it locks " +
              "still apply (and are still watched), and so does the `config` attr: a build " +
              "that relies on a policy puts it in the `config` file. Verification stays " +
              "on whatever the remaining tiers ask for. Use this when a corporate managed " +
              "config must not reach the build; it also opts out of the exit-78 gate a " +
              "required-but-unsynced managed config raises.",
    ),
}

# The resolved-policy attr schema: splatted next to CONFIG_ATTRS by
# every repository rule that runs ocx, and by the ocx.policy() tag class in
# extensions.bzl so one wording serves both. Normally threaded from that single
# root-only tag via resolve_policy() + policy_kwargs(); set directly on the
# public rules it bypasses the root-only guard, which governs the tag alone.
POLICY_ATTRS = {
    "allow_unverified": attr.bool(
        default = False,
        doc = "When true, sets OCX_NO_VERIFY=1 for every invocation — ocx's own documented " +
              "equivalent of `--no-verify`, so no verify flag is ever put on an argv. For " +
              "every registry of the build it turns off the signature check of every " +
              "package (the publishers an index lists and every `[[trust.policy]]`), every " +
              "refusal that check raises (a publisher mismatch, and `signatures = " +
              "\"required\"` unless the system config locks it) and the signature check of " +
              "the index catalog (an `index_signature = \"enforce\"` refusal included). A " +
              "config layer or patch rule set has no opt-out. " +
              "When false, OCX_NO_VERIFY=0 is written anyway, so an " +
              "ambient value cannot switch verification off. It cannot switch verification " +
              "*on*: a fetch verifies under a `[[trust.policy]]` of the config, or under " +
              "the publishers the index lists for a package, and a request that names a " +
              "digest reads those from a committed copy of the package root, which the " +
              "scratch OCX_HOME of a fetch lacks. One setting refuses this attr: a " +
              "`signatures = \"required\"` that the system config locks for a registry " +
              "(exit 81). A locked `[[trust.policy]]` or `index_signature` does not.",
    ),
    "allow_yanked": attr.bool(
        default = False,
        doc = "Whether resolution may fall back to a yanked release — sets " +
              "OCX_ALLOW_YANKED for every invocation.",
    ),
}

# resolve_policy() errors. Held in constants so a guard test can
# assert on the fragment without spelling it at its own call site
# (.claude/rules/starlark.md).
POLICY_NON_ROOT_MSG = "rules_ocx: ocx.policy() may only be used by the root module (used by '{}')"
POLICY_DUPLICATE_MSG = "rules_ocx: at most one ocx.policy() tag is allowed"

# What every resolve_policy() answer carries when no tag decided it: the
# no-tag case and both error cases. Spelled once so a third policy attr is
# one edit rather than three that can disagree.
_NO_POLICY = {"allow_unverified": False, "allow_yanked": False}

def resolve_policy(instances):
    """Reduces every ocx.policy() tag instance in the module graph to one pair.

    Root-only and at most one: a dependency that loosened the graph's trust
    posture would decide what the *workspace* installs, and a second tag is two
    answers to a one-answer question. Both are reported rather than silently
    dropped — the ecosystem majority ignores a non-root customization tag, but
    for a security surface a loud stop beats a quiet drop
    (.agents/adr/adr_0001_policy-tag-and-env-classes.md), and it
    matches the sibling `download`/`project` tags in this same extension.

    Pure, like resolve_platforms(): the error is returned, not raised, so the
    extension impl fail()s at one place before declaring any repository.

    Args:
        instances: list of struct(module, is_root, allow_unverified, allow_yanked) —
            one per `ocx.policy()` tag over every module.

    Returns:
        struct(error, allow_unverified, allow_yanked).
        A non-empty `error` (POLICY_NON_ROOT_MSG or POLICY_DUPLICATE_MSG) means
        the caller must fail() before declaring any repo.
    """
    resolved = struct(error = "", **_NO_POLICY)
    for i, tag in enumerate(instances):
        if not tag.is_root:
            return struct(error = POLICY_NON_ROOT_MSG.format(tag.module), **_NO_POLICY)
        if i > 0:
            return struct(error = POLICY_DUPLICATE_MSG, **_NO_POLICY)
        resolved = struct(
            error = "",
            allow_unverified = tag.allow_unverified,
            allow_yanked = tag.allow_yanked,
        )
    return resolved

def policy_kwargs(policy):
    """The resolved policy as the POLICY_ATTRS kwargs a repo rule declares.

    Splatted at every repository declaration that runs ocx, so a third
    policy attr is one row in POLICY_ATTRS plus one field here rather than
    three hand-written kwarg lists that can disagree — and a dropped kwarg
    would fall back to the same `False` the default carries, i.e. be invisible.

    Args:
        policy: the resolve_policy() struct.

    Returns:
        {POLICY_ATTRS key: resolved value}.
    """
    return {key: getattr(policy, key) for key in POLICY_ATTRS}

def policy_exports(allow_unverified, allow_yanked):
    """The OCX_NO_VERIFY/OCX_ALLOW_YANKED pair a resolved policy exports.

    Both keys are always present, and that presence is the neutralization: the
    two variables are `explicit` rows, never read from the ambient environment,
    so writing "0" is what shadows an OCX_NO_VERIFY exported three layers up in
    a CI image.

    Args:
        allow_unverified: resolved ocx.policy() `allow_unverified`.
        allow_yanked: resolved ocx.policy() `allow_yanked`.

    Returns:
        {"OCX_NO_VERIFY": "0"|"1", "OCX_ALLOW_YANKED": "0"|"1"} — both keys
        always present, which is the neutralization of any ambient value.
    """
    return {
        "OCX_NO_VERIFY": "1" if allow_unverified else "0",
        "OCX_ALLOW_YANKED": "1" if allow_yanked else "0",
    }

# A translucent `path` row names a file ocx opens *and* Bazel has to watch, and
# ctx.watch() takes absolute paths only. A relative ambient value would be
# forwarded and silently left unwatched, so it is refused rather than
# half-honoured — same reasoning as is_absolute_path() above. The message names
# the row's own attr.
RELATIVE_ENV_PATH_MSG = ("rules_ocx: {} must be an absolute path, got '{}' — a repository rule runs " +
                         "from Bazel's own working directory, so a relative value names a different " +
                         "file than it does in your shell and Bazel cannot watch it. Export an " +
                         "absolute path, or set the `{}` attr.")

# An OCX_CONFIG value is a path list split like `PATH` (std::env::split_paths: `:`
# on Unix, `;` on Windows), so a `config` path holding the separator would reach
# ocx as two files. The ambient value is split the same way, without ocx's
# Windows quote handling: no quote-aware split here.
CONFIG_SEPARATOR_MSG = ("rules_ocx: the `{attr}` attribute resolves to '{path}', which contains '{sep}', " +
                        "the separator of the {key} path list: ocx would read it as two files. " +
                        "Move the file to a path without it.")

def path_list_separator(is_windows):
    """The separator of a `PATH`-style list on the host.

    Args:
        is_windows: host flag (from host_info()).

    Returns:
        ";" on Windows, ":" elsewhere.
    """
    return ";" if is_windows else ":"

def path_list_entry_error(key, attr, path, is_windows):
    """The refusal of a path that ocx would split when it is written into a path-list variable (pure).

    Args:
        key: the variable, for the message.
        attr: the attribute the path comes from, for the message.
        path: the resolved absolute path.
        is_windows: host flag (from host_info()).

    Returns:
        error string, "" when the path survives the split whole.
    """
    sep = path_list_separator(is_windows)
    if sep in path:
        return CONFIG_SEPARATOR_MSG.format(attr = attr, path = path, sep = sep, key = key)
    return ""

def make_ocx_env(ctx, host):
    """Assembles the environment for ocx invocations from this repo rule.

    Also registers the host's ambient config tiers as watched inputs, so a
    site config edit — including an `ocx config update` refreshing the managed
    snapshot — refetches the repos that consumed it.

    Every key comes from OCX_ENV_CLASSES: `pinned` rows are written first,
    `site` and `translucent` rows are read with ctx.getenv() (which is what
    registers them with Bazel), `translucent` rows are then overridden by their
    attr, and the `explicit` pair is written last from the resolved
    ocx.policy(). The weakening knobs are never read from the environment at
    all — an exported OCX_NO_VERIFY must not decide what this build verifies.

    Args:
        ctx: repository_ctx with the CONFIG_ATTRS and POLICY_ATTRS attrs.
        host: host_info() struct.

    Returns:
        struct(env = dict for repository_ctx.execute, home = resolved OCX_HOME).
    """

    # The store always lives inside the repository being fetched: the client's
    # own OCX_HOME never reaches an ocx call, and a path under the working
    # directory is absolute by construction.
    home = str(ctx.path(".ocx_home"))

    # `ocx exec` exports OCX_PROJECT (possibly relative) into child processes;
    # a bazel invoked that way would leak it into every repo-rule ocx call,
    # which runs from a different cwd. Project context only ever comes from
    # explicit --project flags here, so neutralize it — along with the other
    # ambient knobs that break rather than steer an invocation.
    #
    # OCX_NO_CONFIG_REFRESH: the background managed-config refresh wants a TTY
    # no repo rule ever has. Pinned off explicitly rather than trusting ocx's
    # TTY probe — the CLI is version-unstable (invariant 2).
    env = {"OCX_HOME": home}
    for key in _rows("pinned"):
        env[key] = OCX_ENV_CLASSES[key].value
    for key in _rows("site") + _rows("translucent"):
        value = ctx.getenv(key)
        if value != None:
            env[key] = value

    # OCX_NO_CONFIG only prunes the *discovered* tiers: ocx loads an explicit
    # OCX_CONFIG regardless. Empty is ocx's documented "treat as unset"; the
    # attrs below then reinstate whatever the caller did ask for.
    if ctx.attr.no_config:
        for key, row in OCX_ENV_CLASSES.items():
            if row.hermetic:
                env[key] = ""

    # Attrs beat the ambient environment: a bool row is only ever turned on
    # (its "off" is the ambient answer), a path row becomes the resolved file,
    # and ctx.watch() is what registers that file with Bazel — ctx.path()
    # alone watches nothing. A surviving
    # ambient path row is watched instead — it names a file ocx reads that
    # Bazel would otherwise never see, so editing an ambient site config would
    # not refetch, and a relative one that cannot be watched is refused rather
    # than forwarded unwatched. A row the block above blanked is "" and is
    # skipped by the emptiness test, which is the whole of the no_config case.
    for key in _rows("translucent"):
        row = OCX_ENV_CLASSES[key]
        override = getattr(ctx.attr, row.attr)
        if override:
            if row.path:
                ctx.watch(override)
                env[key] = str(ctx.path(override))
                err = path_list_entry_error(key, row.attr, env[key], host.is_windows) if row.path_list else ""
                if err:
                    fail(err)
            else:
                env[key] = "1"
        elif row.path and env.get(key, ""):
            for entry in env[key].split(path_list_separator(host.is_windows)) if row.path_list else [env[key]]:
                # An empty entry is skipped, as ocx skips it.
                if not entry:
                    continue
                if not is_absolute_path(entry, host.is_windows):
                    fail(RELATIVE_ENV_PATH_MSG.format(key, entry, row.attr))
                ctx.watch(entry)

    # The weakening pair, written last and unconditionally: these two rows are
    # never read from the environment, so this is the only thing that decides
    # them — and their presence shadows whatever the CI image exported.
    env.update(policy_exports(ctx.attr.allow_unverified, ctx.attr.allow_yanked))

    # Under no_config ocx still loads the system tier, so it is still watched.
    # Only the variables those paths use are read: each getenv is a cache-key input.
    no_config = ctx.attr.no_config or truthy(ctx.getenv("OCX_NO_CONFIG"))
    for path in ambient_config_paths(
        host.is_windows,
        host.ocx_platform.startswith("darwin"),
        {key: ctx.getenv(key) or "" for key in config_home_env(host.is_windows, host.ocx_platform.startswith("darwin"), no_config)},
        no_config,
    ):
        # ambient_config_paths() derives its tiers from HOME/APPDATA/ProgramFiles,
        # none of which it tests for absoluteness — a relative one would
        # crash ctx.watch(). Skip the tier instead.
        if is_absolute_path(path, host.is_windows):
            ctx.watch(path)
    return struct(env = env, home = home)

def ocx_bin(ctx):
    """Resolves the ocx binary path from the rule's `ocx` label attribute.

    On Windows the executable lives next to the stable `ocx` file as
    `ocx.exe`; prefer it when present.

    Watches the binary, so an `ocx.download(version = …)` change refetches
    every repo that binary produced.

    Args:
        ctx: repository_ctx with an `ocx` label attr.

    Returns:
        path object of the executable to invoke.
    """
    ctx.watch(ctx.attr.ocx)
    stable = ctx.path(ctx.attr.ocx)
    exe = stable.dirname.get_child(stable.basename + ".exe")
    return exe if exe.exists else stable

def execute_ocx(ctx, binary, args, env, is_windows):
    """Runs the ocx CLI once, retrying only a transient failure.

    A sysexit 75 is ocx's own "transient, retry me", raised when the registry
    times out or reports capacity exceeded; it is retried twice with a linear
    backoff. Any other result is settled on the first answer.

    Args:
        ctx: repository_ctx or module_ctx.
        binary: path of the ocx executable.
        args: argv after the binary.
        env: environment dict (from make_ocx_env().env).
        is_windows: host flag (from host_info()); Windows has no `sleep`.

    Returns:
        The execution result, successful or not, so a caller can clean up
        before it fails.
    """
    result = None
    attempts = _TRANSIENT_RETRIES + 1
    for attempt in range(attempts):
        result = ctx.execute([str(binary)] + args, environment = env, timeout = 600)
        if result.return_code not in _RETRYABLE:
            break

        # ponytail: linear 1s, 2s, … — back-to-back execs span microseconds
        # while a registry rate-limit window spans seconds. The right ceiling
        # is a registry-policy question; make the schedule an attribute once a
        # real registry's limits are known. No Batch `sleep`, so Windows keeps
        # retrying immediately. `sleep` runs through an absolute /bin/sh, with
        # an explicit PATH: the bare `sleep` argv would otherwise resolve
        # against whatever PATH the repository rule inherited (CWE-426).
        if not is_windows and attempt + 1 < attempts:
            ctx.execute(
                ["/bin/sh", "-c", 'sleep "$0"', str(attempt + 1)],
                environment = {"PATH": "/usr/bin:/bin"},
            )
    return result

def run_ocx(ctx, binary, args, env, what, is_windows, extra_hint = None):
    """Runs the ocx CLI, mapping a failure to an actionable message.

    Args:
        ctx: repository_ctx or module_ctx.
        binary: path of the ocx executable.
        args: argv after the binary.
        env: environment dict (from make_ocx_env().env).
        what: short human description used in error messages.
        is_windows: host flag (from host_info()); Windows has no `sleep`.
        extra_hint: optional function exit code -> text; a non-empty result is
            appended as one more `hint:` line.

    Returns:
        stdout string.
    """
    result = execute_ocx(ctx, binary, args, env, is_windows)
    if result.return_code == 0:
        return result.stdout
    fail(ocx_failure_message(what, args, result, extra_hint(result.return_code) if extra_hint else ""))

def ocx_failure_message(what, args, result, extra = ""):
    """The message of a failed ocx run (pure): the exit code, argv, stderr and the hints.

    Args:
        what: short human description of the run.
        args: argv after the binary.
        result: the execution result (return_code, stderr).
        extra: optional text appended as one more `hint:` line.

    Returns:
        The message, starting `rules_ocx:`.
    """
    hint = SYSEXIT_HINTS.get(result.return_code, "")
    return "rules_ocx: {} failed (exit {}): ocx {}\n{}{}{}".format(
        what,
        result.return_code,
        " ".join([str(a) for a in args]),
        result.stderr.strip(),
        "\nhint: " + hint if hint else "",
        "\nhint: " + extra if extra else "",
    )

# The argv after the binary of the one `config` run a rule makes. It writes the
# managed-config snapshot into the scratch OCX_HOME the run was given, and
# nowhere else (AGENTS.md invariant 5).
_SYNC_ARGV = ["--format", "json", "config", "update"]

# Appended to the failure of the sync: ocx names the cause, this names the source.
SYNC_HINT = ("the managed config comes from OCX_MANAGED_CONFIG or from a `[managed]` seed in a config file; " +
             "fix the address or the registry access, or set no_config = True to ignore the managed config")

# The first ocx that knows `--vendor-patches` and `--no-vendor-patches`.
VENDOR_PATCHES_MIN_OCX = "0.7.0"

def sync_report_configured(stdout):
    """Reads the report of `ocx config update` (pure; never fails).

    Args:
        stdout: the report text (`--format json`).

    Returns:
        struct(configured, error): configured is False for status `not_configured`, True for any other status;
        error is empty unless the text is not a JSON object.
    """
    text = stdout.strip()
    report = json.decode(text, default = None) if text.startswith("{") else None
    if type(report) != "dict":
        return struct(configured = False, error = "rules_ocx: `ocx config update` printed no JSON report: {}".format(repr(text[:80])))
    return struct(configured = report.get("status") != "not_configured", error = "")

def sync_managed_config_result(ctx, binary, env, is_windows):
    """Like `sync_managed_config`, but a failed sync is returned, not raised, so the caller can clean up first.

    Args:
        ctx: repository_ctx or module_ctx.
        binary: path of the ocx executable.
        env: the environment of the ocx run this sync precedes.
        is_windows: host flag.

    Returns:
        struct(configured, error): error is empty unless the sync failed.
    """
    if truthy(env.get("OCX_NO_CONFIG")):
        return struct(configured = False, error = "")
    result = execute_ocx(ctx, binary, _SYNC_ARGV, env, is_windows)
    if result.return_code != 0:
        return struct(configured = False, error = ocx_failure_message("syncing the managed config (ocx config update)", _SYNC_ARGV, result, SYNC_HINT))
    return sync_report_configured(result.stdout)

def sync_managed_config(ctx, binary, env, is_windows):
    """Syncs the managed config into the scratch OCX_HOME of `env`, before an ocx run that loads configuration.

    With no managed source configured, ocx stores nothing and exits 0. A
    failure fails the fetch with the exit code's hint and one that names the
    source. Skipped under `OCX_NO_CONFIG`, which drops the managed tier. The
    run gets the environment of the run it precedes, so both see the same
    home, mirrors and credentials.

    Args:
        ctx: repository_ctx or module_ctx.
        binary: path of the ocx executable.
        env: the environment of the ocx run this sync precedes.
        is_windows: host flag.

    Returns:
        True when a managed source was configured, False when none was or the sync was skipped.
    """
    synced = sync_managed_config_result(ctx, binary, env, is_windows)
    if synced.error:
        fail(synced.error)
    return synced.configured

def make_isolated_ocx_env(rctx, home):
    """Environment for one ocx call run against a throwaway OCX_HOME.

    `home` is a fresh directory inside the working directory that the caller
    deletes before returning. HOME and the process environment are inherited;
    no credential or secret variable is read through getenv.

    Args:
        rctx: repository_ctx.
        home: path of the fresh OCX_HOME.

    Returns:
        struct(env, home).
    """
    os_name = rctx.os.name.lower()

    # make_ocx_env keeps the client's own OCX_HOME out of
    # every read and watch; only the home path itself differs. getenv() is
    # reached for the OCX_ENV_CLASSES rows alone, none of them a credential.
    host = struct(
        is_windows = os_name.startswith("windows"),
        ocx_platform = "darwin/" if os_name.startswith("mac") else "",
    )
    env = dict(make_ocx_env(rctx, host).env)
    env["OCX_HOME"] = home
    return struct(env = env, home = home)
