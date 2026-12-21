# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Unit tests for the pure helpers in ocx/private/repo_utils.bzl."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//ocx/private:platforms.bzl", "host_info")
load(
    "//ocx/private:repo_utils.bzl",
    "OCX_ENV_CLASSES",
    "SYNC_HINT",
    "SYSEXIT_HINTS",
    "ambient_config_paths",
    "config_home_env",
    "is_absolute_path",
    "make_ocx_env",
    "ocx_failure_message",
    "path_list_entry_error",
    "run_ocx",
    "sync_managed_config",
    "sync_managed_config_result",
    "sync_report_configured",
    "truthy",
)

def _replay_ctx(codes, calls, sleeps = None):
    """A repository_ctx stand-in replaying a scripted sequence of exit codes.

    Args:
        codes: return codes to hand back, one per ocx invocation; the last is
            repeated once exhausted.
        calls: mutable list every ocx argv is appended to, so a test can count
            the attempts run_ocx() actually made.
        sleeps: mutable list every backoff exec's environment is appended to,
            or None to ignore them.

    Returns:
        the fake ctx struct.
    """

    # buildifier: disable=unused-variable
    def execute(argv, environment = None, timeout = None):
        # The backoff sleep is not an attempt.
        if argv[0] == "/bin/sh":
            if sleeps != None:
                sleeps.append(environment)
            return struct(return_code = 0, stdout = "", stderr = "")
        calls.append(argv)
        code = codes[min(len(calls), len(codes)) - 1]
        return struct(return_code = code, stdout = "out{}".format(code), stderr = "boom")

    return struct(execute = execute)

def _env_ctx(
        env = {},
        no_config = False,
        config = None,
        allow_unverified = False,
        allow_yanked = False,
        reads = None):
    """A repository_ctx stand-in for make_ocx_env().

    `path` returns the string it was given, resolved against a fixed repo root
    when it is a bare name (which is how the isolated OCX_HOME is built): these two
    only ever str() the result, and the fetched-file semantics play no part in
    what is asserted. Every ctx.watch() lands in the returned struct's
    `watched` list — the watch set is a contract of its own, since Bazel
    cannot invalidate on a file no rule ever declared reading.

    Args:
        env: the ambient environment ctx.getenv() reads.
        no_config: the `no_config` attr.
        config: the `config` attr (a path string stands in for the label).
        allow_unverified: the POLICY_ATTRS `allow_unverified` attr.
        allow_yanked: the POLICY_ATTRS `allow_yanked` attr.
        reads: mutable list every ctx.getenv() name is appended to, or None.

    Returns:
        the fake ctx struct.
    """

    watched = []

    def getenv(key):
        if reads != None:
            reads.append(key)
        return env.get(key)

    def path(p):
        return p if is_absolute_path(p, False) else "/repo/" + p

    def watch(p):
        watched.append(p)
        return None

    def read(label):
        return "# staged from {}\n".format(label)

    # buildifier: disable=unused-variable
    def file(name, content, executable = False):
        return None

    return struct(
        getenv = getenv,
        path = path,
        watch = watch,
        watched = watched,
        read = read,
        file = file,
        name = "test_repo",
        attr = struct(
            no_config = no_config,
            config = config,
            allow_unverified = allow_unverified,
            allow_yanked = allow_yanked,
        ),
    )

# The ambient environment the config tests steer: every channel `no_config`
# has to close, plus one it must leave alone — and the hostile CI image an
# ocx.policy() build has to be immune to.
_AMBIENT = {
    "OCX_HOME": "/home/u/.ocx",
    "OCX_CONFIG": "/site/config.toml",
    "OCX_MIRRORS": "https://mirror.example",
    # The two weakening knobs, exported three layers up in a CI image, and an
    # ambient OCX_NO_PROJECT=0 that the pinned "1" has to override.
    "OCX_NO_VERIFY": "1",
    "OCX_ALLOW_YANKED": "1",
    "OCX_NO_PROJECT": "0",
}

def _make_ocx_env_test_impl(ctx):
    """What the fetch-time environment blanks, neutralizes and forwards."""
    env = unittest.begin(ctx)
    host = host_info("linux", "amd64")

    ambient = make_ocx_env(_env_ctx(env = _AMBIENT), host).env
    asserts.equals(env, "/repo/.ocx_home", ambient["OCX_HOME"])
    asserts.equals(env, "/site/config.toml", ambient["OCX_CONFIG"])
    asserts.equals(env, "https://mirror.example", ambient["OCX_MIRRORS"])

    # Knobs that break rather than steer an invocation. OCX_PROJECT is a path
    # whose empty value is unset; OCX_QUIET is a boolean pinned to "0".
    asserts.equals(env, "", ambient["OCX_PROJECT"])
    asserts.equals(env, "0", ambient["OCX_QUIET"])
    asserts.equals(env, "1", ambient["OCX_NO_CONFIG_REFRESH"])

    # OCX_NO_PROJECT is pinned on, closing the CWD walk the package tier would
    # otherwise run from the fetch directory. An ambient "0" reopens it.
    asserts.equals(env, "1", ambient["OCX_NO_PROJECT"])

    # The weakening knobs are explicit-only. An OCX_NO_VERIFY exported
    # by whatever shell or CI image started Bazel must not decide what this
    # build verifies — with no ocx.policy() tag both read "0", and their
    # presence is what shadows the inherited "1".
    asserts.equals(env, "0", ambient.get("OCX_NO_VERIFY", "<absent>"))
    asserts.equals(env, "0", ambient.get("OCX_ALLOW_YANKED", "<absent>"))

    # The resolved policy is the only thing that can loosen either.
    loose = make_ocx_env(
        _env_ctx(env = _AMBIENT, allow_unverified = True, allow_yanked = True),
        host,
    ).env
    asserts.equals(env, "1", loose.get("OCX_NO_VERIFY", "<absent>"))
    asserts.equals(env, "1", loose.get("OCX_ALLOW_YANKED", "<absent>"))

    # no_config: OCX_NO_CONFIG prunes only the *discovered* tiers, so an
    # ambient OCX_CONFIG is blanked as well.
    hermetic = _env_ctx(env = _AMBIENT, no_config = True)
    blanked = make_ocx_env(hermetic, host).env
    asserts.equals(env, "1", blanked["OCX_NO_CONFIG"])
    asserts.equals(env, "", blanked["OCX_CONFIG"], "OCX_CONFIG survived no_config")

    # The attrs are what the caller did ask for, so they are reinstated over
    # the blanks.
    attrs = make_ocx_env(
        _env_ctx(
            env = _AMBIENT,
            no_config = True,
            config = "/w/cfg.toml",
        ),
        host,
    ).env
    asserts.equals(env, "/w/cfg.toml", attrs["OCX_CONFIG"])

    # A translucent label attr replaces the ambient value and is watched —
    # ctx.path() alone registers nothing; the shadowed ambient file is not,
    # because nothing reads it.
    replaced = _env_ctx(env = _AMBIENT, config = "/w/cfg.toml")
    asserts.equals(env, "/w/cfg.toml", make_ocx_env(replaced, host).env["OCX_CONFIG"])

    # The separator is the host's: `:` is a drive letter on Windows and `;` is
    # an ordinary character in a Unix path.
    asserts.equals(env, "/w/a;b.toml", make_ocx_env(_env_ctx(config = "/w/a;b.toml"), host).env["OCX_CONFIG"])
    asserts.equals(env, "", path_list_entry_error("OCX_CONFIG", "config", "C:\\w\\cfg.toml", True))
    asserts.true(env, path_list_entry_error("OCX_CONFIG", "config", "C:\\w\\a;b.toml", True), "`;` splits on Windows")
    asserts.true(env, "/w/cfg.toml" in replaced.watched, "the attr config is not watched")
    asserts.false(env, "/site/config.toml" in replaced.watched, "the shadowed ambient config is still watched")

    # no_config (attr or ambient OCX_NO_CONFIG) keeps the system tier in the
    # watch set and drops the user tier.
    for nc_ctx in [
        _env_ctx(env = {"HOME": "/home/u"}, no_config = True),
        _env_ctx(env = {"HOME": "/home/u", "OCX_NO_CONFIG": "1"}),
    ]:
        make_ocx_env(nc_ctx, host)
        asserts.equals(env, ["/etc/ocx/config.toml"], nc_ctx.watched)
    open_ctx = _env_ctx(env = {"HOME": "/home/u"})
    make_ocx_env(open_ctx, host)
    asserts.equals(env, ["/etc/ocx/config.toml", "/home/u/.config/ocx/config.toml"], open_ctx.watched)
    win_ctx = _env_ctx(env = {"ProgramFiles": "C:\\PF", "APPDATA": "C:\\A"})
    make_ocx_env(win_ctx, host_info("windows 10", "amd64"))
    asserts.equals(env, ["C:\\PF\\ocx\\config.toml", "C:\\A\\ocx\\config.toml"], win_ctx.watched)

    # The store lives inside the repository being fetched, which cannot be
    # watched — so ocx's ~/.ocx rung is dropped rather than pointed at a path
    # that will not exist on the next machine, and the client's own OCX_HOME
    # (an ambient /home/u/.ocx here) never reaches the call.
    isolated = _env_ctx(env = _AMBIENT)
    asserts.equals(env, "/repo/.ocx_home", make_ocx_env(isolated, host).env["OCX_HOME"])
    asserts.false(
        env,
        "/repo/.ocx_home/sigstore/trusted-root.json" in isolated.watched,
        "an in-repository trust root is watched",
    )
    asserts.false(
        env,
        "/home/u/.ocx/sigstore/trusted-root.json" in isolated.watched,
        "the client's OCX_HOME trust-root rung is watched",
    )
    return unittest.end(env)

def _config_path_list_test_impl(ctx):
    """An ambient OCX_CONFIG is a path list: each entry is watched, none is the whole value."""
    env = unittest.begin(ctx)
    for host, value, entries in [
        (host_info("linux", "amd64"), "/a/one.toml::/b/two.toml", ["/a/one.toml", "/b/two.toml"]),
        (host_info("windows", "amd64"), "C:\\a\\one.toml;;D:\\b\\two.toml", ["C:\\a\\one.toml", "D:\\b\\two.toml"]),
    ]:
        listed = _env_ctx(env = {"OCX_CONFIG": value})
        asserts.equals(env, value, make_ocx_env(listed, host).env["OCX_CONFIG"], "forwarded verbatim")
        for entry in entries:
            asserts.true(env, entry in listed.watched, entry + " was not watched")
        asserts.false(env, value in listed.watched, "the whole list was handed to ctx.watch()")
    return unittest.end(env)

# The env vars AGENTS.md pins as forwarded to every ocx invocation —
# the site and translucent rows of OCX_ENV_CLASSES, in table order. getenv()
# is what registers them with Bazel, so dropping one silently stops a build
# from re-fetching when it changes.
_PASSTHROUGH_ENV = [
    "OCX_MIRRORS",
    "OCX_INSECURE_REGISTRIES",
    "OCX_OFFLINE",
    "OCX_FROZEN",
    "OCX_REMOTE",
    "OCX_JOBS",
    "OCX_INDEX",
    "OCX_DEFAULT_REGISTRY",
    "OCX_MANAGED_CONFIG",
    "OCX_EXTRA_CA_CERTS",
    "OCX_VENDOR_PATCHES",
    "OCX_CONFIG",
    "OCX_NO_CONFIG",
]

def _passthrough_env_test_impl(ctx):
    """All 13 forwarded env vars, and nothing else."""
    env = unittest.begin(ctx)
    forwarded = [key for key, row in OCX_ENV_CLASSES.items() if row.cls in ["site", "translucent"]]
    asserts.equals(env, _PASSTHROUGH_ENV, forwarded)
    asserts.equals(env, 13, len(forwarded))

    # The weakening pair is explicit-only: reading either with getenv() puts
    # an ambient value back in charge of what the build verifies and accepts,
    # which is the whole point of ocx.policy(). Tracked-and-wrong is still
    # wrong — invalidation records that the answer changed, never that it was
    # weakened.
    for key in ["OCX_NO_VERIFY", "OCX_ALLOW_YANKED"]:
        asserts.false(env, key in forwarded, key + " must never be read from the environment")

    # Resolved or pinned, never forwarded verbatim.
    for key in ["OCX_HOME", "OCX_NO_CONFIG_REFRESH", "OCX_PROJECT", "OCX_QUIET", "OCX_NO_PROJECT"]:
        asserts.false(env, key in forwarded, key + " is not a passthrough")
    return unittest.end(env)

def _run_ocx_retry_test_impl(ctx):
    """Only a transient sysexit buys another registry round-trip."""
    env = unittest.begin(ctx)

    # 75 is ocx's own "transient, retry me": retried twice, with a backoff.
    calls = []
    sleeps = []
    asserts.equals(env, "out0", _run_ocx(_replay_ctx([75, 75, 0], calls, sleeps)))
    asserts.equals(env, 3, len(calls))

    # The backoff shells out to an absolute /bin/sh, but the bare `sleep` in
    # it would resolve against whatever PATH the repository rule inherited
    # (CWE-426) — so the exec carries its own.
    asserts.equals(env, 2, len(sleeps))
    asserts.equals(env, {"PATH": "/usr/bin:/bin"}, sleeps[0])

    # A first-attempt success costs exactly one call.
    calls = []
    asserts.equals(env, "out0", _run_ocx(_replay_ctx([0], calls)))
    asserts.equals(env, 1, len(calls))
    return unittest.end(env)

def _run_ocx(fake):
    """run_ocx() against a fake ctx, with the arguments a test does not vary."""
    return run_ocx(fake, "/fake/ocx", ["vendor", "pkg"], {}, "vendoring pkg", False)

# Guards whose whole point is a fail(), which a unittest impl cannot catch:
# {case: fragment the message must carry}. Every case is exercised through a
# target whose analysis is expected to fail — a case that *succeeds* returns
# normally from _guard_impl and the analysistest reports it as a miss.
_GUARD_CASES = {
    # A permanent sysexit must not buy a second registry round-trip. The
    # scripted 0 behind it succeeds if — and only if — the code was retried.
    "retry_69": "exit 69",
    "retry_74": "exit 74",
    "retry_79": "exit 79",
    "retry_80": "exit 80",
    "retry_81": "exit 81",
    "retry_65": "exit 65",
    "retry_64": "exit 64",
    "retry_77": "exit 77",
    "retry_78": "exit 78",
    "retry_82": "exit 82",
    # A relative ambient translucent `path` row is forwarded to ocx but
    # unwatchable, so it is refused rather than silently left unwatched.
    "relative_translucent_path": "must be an absolute path",
    "relative_config_list_entry": "must be an absolute path",
    # ocx splits OCX_CONFIG on the list separator, so a `config` path that holds
    # one would reach it as two files. The fragment is the message's own words,
    # which the case's call site does not spell.
    "config_attr_separator_unix": "path list: ocx would read it as two files",
    "config_attr_separator_windows": "path list: ocx would read it as two files",
    # The sysexits a verifying fetch or a config load raises. Each case scripts a
    # trailing 0 that is reached only on a retry, so the same target proves the
    # hint text *and* that _RETRYABLE did not grow: auto-retrying 82 would cost
    # three round-trips on an unsupported key backend that never clears.
    "sysexit_77": "certificate identity",
    "sysexit_78": "invalid or retired value",
    "sysexit_82": "needs a newer ocx",
}

def _guard_impl(ctx):
    case = ctx.attr.case
    if case.startswith("retry_") or case.startswith("sysexit_"):
        # The trailing 0 is reached only when the leading code was retried.
        code = case.split("_")[1]
        _run_ocx(_replay_ctx([int(code), 0], []))
    elif case == "relative_translucent_path":
        make_ocx_env(
            _env_ctx(env = {"OCX_HOME": "/home/u/.ocx", "OCX_CONFIG": "./site.toml"}),
            host_info("linux", "amd64"),
        )
    elif case == "relative_config_list_entry":
        make_ocx_env(
            _env_ctx(env = {"OCX_HOME": "/home/u/.ocx", "OCX_CONFIG": "/a/one.toml:two.toml"}),
            host_info("linux", "amd64"),
        )
    elif case == "config_attr_separator_unix":
        make_ocx_env(_env_ctx(config = "/w/a:b.toml"), host_info("linux", "amd64"))
    elif case == "config_attr_separator_windows":
        make_ocx_env(_env_ctx(config = "/w/a;b.toml"), host_info("windows", "amd64"))
    else:
        fail("test bug: unknown guard case '{}'".format(case))
    return []

_guard = rule(implementation = _guard_impl, attrs = {"case": attr.string()})

def _guard_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected)
    return analysistest.end(env)

guard_test = analysistest.make(
    _guard_test_impl,
    expect_failure = True,
    attrs = {"expected": attr.string()},
)

def _ambient_config_paths_test_impl(ctx):
    env = unittest.begin(ctx)
    posix_env = {"XDG_CONFIG_HOME": "/x/cfg", "HOME": "/home/u", "APPDATA": ""}

    # Linux: /etc tier, then the XDG user config.
    asserts.equals(env, [
        "/etc/ocx/config.toml",
        "/x/cfg/ocx/config.toml",
    ], ambient_config_paths(False, False, posix_env))

    # Unset XDG_CONFIG_HOME falls back to ~/.config; so does a relative one.
    for xdg in ["", "cfg"]:
        paths = ambient_config_paths(
            False,
            False,
            {"XDG_CONFIG_HOME": xdg, "HOME": "/home/u"},
        )
        asserts.equals(env, ["/etc/ocx/config.toml", "/home/u/.config/ocx/config.toml"], paths)

    # macOS ignores XDG entirely.
    asserts.equals(env, [
        "/etc/ocx/config.toml",
        "/home/u/Library/Application Support/ocx/config.toml",
    ], ambient_config_paths(False, True, posix_env))

    # Windows: %ProgramFiles%\ocx\config.toml, then APPDATA, backslashes, no /etc tier.
    asserts.equals(env, [
        "D:\\PF\\ocx\\config.toml",
        "C:\\Users\\u\\AppData\\Roaming\\ocx\\config.toml",
    ], ambient_config_paths(
        True,
        False,
        {"ProgramFiles": "D:\\PF", "APPDATA": "C:\\Users\\u\\AppData\\Roaming", "HOME": "", "XDG_CONFIG_HOME": ""},
    ))

    # Windows without APPDATA: the system tier only. Unset, empty or
    # POSIX-absolute ProgramFiles falls back to the default install path.
    for pf in [None, "", "/home/u"]:
        asserts.equals(env, ["C:\\Program Files\\ocx\\config.toml"], ambient_config_paths(
            True,
            False,
            {"ProgramFiles": pf} if pf != None else {"APPDATA": "", "HOME": "/home/u", "XDG_CONFIG_HOME": "/x/cfg"},
        ))

    # no_config: ocx still loads the system tier (locked sections apply) and
    # nothing else — on every host OS.
    asserts.equals(env, ["/etc/ocx/config.toml"], ambient_config_paths(False, False, posix_env, True))
    asserts.equals(env, ["/etc/ocx/config.toml"], ambient_config_paths(False, True, posix_env, True))
    asserts.equals(env, ["D:\\PF\\ocx\\config.toml"], ambient_config_paths(
        True,
        False,
        {"ProgramFiles": "D:\\PF", "APPDATA": "C:\\Users\\u\\AppData\\Roaming"},
        True,
    ))

    # macOS without HOME: no Application Support tier to derive, and XDG stays
    # ignored even though it is the only thing set.
    asserts.equals(env, ["/etc/ocx/config.toml"], ambient_config_paths(
        False,
        True,
        {"HOME": "", "XDG_CONFIG_HOME": "/x/cfg", "APPDATA": "C:\\Users\\u\\AppData\\Roaming"},
    ))

    # Nothing to discover: no env at all.
    asserts.equals(env, ["/etc/ocx/config.toml"], ambient_config_paths(False, False, {}))
    return unittest.end(env)

def _config_home_env_test_impl(ctx):
    """A fetch reads exactly the variables ambient_config_paths() uses, nothing else."""
    env = unittest.begin(ctx)
    asserts.equals(env, ["ProgramFiles", "APPDATA"], config_home_env(True, False, False))
    asserts.equals(env, ["ProgramFiles"], config_home_env(True, False, True))
    asserts.equals(env, ["HOME"], config_home_env(False, True, False))
    asserts.equals(env, [], config_home_env(False, True, True))
    asserts.equals(env, ["XDG_CONFIG_HOME", "HOME"], config_home_env(False, False, False))
    asserts.equals(env, [], config_home_env(False, False, True))
    return unittest.end(env)

def _is_absolute_path_test_impl(ctx):
    """Only a genuinely absolute path for that host is absolute."""
    env = unittest.begin(ctx)

    for path in ["/home/u/.ocx", "/"]:
        asserts.true(env, is_absolute_path(path, False), path + " is absolute on POSIX")

    # A relative OCX_HOME or HOME is what makes repository_ctx.watch() blow up
    # with a raw traceback; `~` is a shell nicety, not a path.
    for path in [".ocx", "~/.ocx", "~\\.ocx", "ocx", "home/u/.ocx", ""]:
        asserts.false(env, is_absolute_path(path, False), repr(path) + " is relative on POSIX")

    for path in [
        "C:\\Users\\u\\.ocx",
        "C:/Users/u/.ocx",
        "c:\\Users\\u\\.ocx",
        "\\\\server\\share\\ocx",
        # Forward-slash UNC, symmetric with the `C:/` spelling — Win32 accepts
        # either separator.
        "//server/share/ocx",
    ]:
        asserts.true(env, is_absolute_path(path, True), path + " is absolute on Windows")

    # Drive-relative is not absolute: one leading backslash means "root of the
    # current drive", `C:x` means "cwd of drive C". `1:/x` and `::/x` have the
    # *shape* of a drive path but no drive letter — without the letter check
    # they read as absolute.
    for path in ["\\Windows\\System32", "C:", "C:ocx", ".ocx", "~\\.ocx", "ocx", "", "1:/x", "::/x"]:
        asserts.false(env, is_absolute_path(path, True), repr(path) + " is relative on Windows")

    # Cross-host: a POSIX root is not a Windows absolute path.
    asserts.false(env, is_absolute_path("/home/u", True), "POSIX root is not absolute on Windows")
    return unittest.end(env)

def _truthy_test_impl(ctx):
    env = unittest.begin(ctx)
    for value in ["1", "y", "yes", "on", "true", "YES", "On", "TRUE"]:
        asserts.true(env, truthy(value), repr(value) + " is truthy")

    # ocx's falsy strings, plus unset and an unrecognized value — the latter is
    # ocx's own error to raise, not this predicate's.
    for value in ["0", "n", "no", "off", "false", "", "maybe"]:
        asserts.false(env, truthy(value), repr(value) + " is not truthy")
    asserts.false(env, truthy(None), "unset is not truthy")
    return unittest.end(env)

# Every sysexit AGENTS.md documents as reachable from a repository rule.
# 83 to 87 are retired numbers, 88 is raised only by --check.
_DOCUMENTED_SYSEXITS = [64, 65, 69, 74, 75, 77, 78, 79, 80, 81, 82]

# (code, fragment): the cause each hint must name.
_HINT_CAUSES = [
    (64, "does not parse"),
    (64, "ocx.toml does not declare"),
    (64, "rekor_url"),
    (64, "removed"),
    (64, "upgrade rules_ocx"),
    (65, "'ocx lock'"),
    (65, "yanked"),
    (65, "refused to vendor"),
    (65, "OCX_EXTRA_CA_CERTS"),
    (65, "do not use the package"),
    (69, "TLS certificate"),
    (69, "OCX_EXTRA_CA_CERTS"),
    (69, "transparency log"),
    (69, "public key"),
    (74, "OCX_EXTRA_CA_CERTS"),
    (75, "did not resolve"),
    (75, "dropped connection"),
    (77, "permissions on Bazel's output base"),
    (77, "certificate identity"),
    (77, "index publisher"),
    (77, "correct the identity or issuer"),
    (77, "do not use the package"),
    (78, "trusted_hosts"),
    (78, "platform with no build"),
    (78, "invalid or retired value"),
    (78, "OCX_AUTH_<registry>_TOKEN"),
    (78, "'ocx config update'"),
    (79, "no build for the requested platform"),
    (79, "drop it from the platforms list"),
    (79, "does not exist"),
    (79, "named explicitly"),
    (79, "Referrers API"),
    (79, "ask the publisher to sign it"),
    (80, "(401 or 403)"),
    (80, "(407)"),
    (80, "'ocx login <registry>'"),
    (81, "OCX_OFFLINE"),
    (81, "OCX_FROZEN"),
    (81, "system config requires signatures"),
    (81, "sign the document"),
    (81, "does not apply to a document"),
    (82, "key backend"),
    (82, "needs a newer ocx"),
]

# The route a failed verification offers, and the codes where one lands: the
# transparency log that refuses to serve its key (69) and a missing signature (79). It sits in
# the last clause, which opens with the one cause it answers, after that cause's
# fix, and says it covers the whole build. The other causes of the same code, and
# the OS-refusal and signer-mismatch causes of 77, carry none.
_UNVERIFIED_ROUTE = "as a last resort, ocx.policy(allow_unverified = True)"
_UNVERIFIED_SCOPE = "accepts unverified content for every package of the build"
_UNVERIFIED_CAVEAT = "(a system config that requires signatures refuses it with exit 81)"
_UNVERIFIED_CODES = {
    69: "for a log that refuses to serve its key, ",
    79: "for a missing signature, ",
}

# The clause the route may not share with: the causes of the same code it does not answer.
_UNRELATED_CAUSES = {
    69: ["TLS certificate", "registry or index error", "check network", "public key"],
    79: ["does not exist", "no build for the requested platform", "named explicitly", "drop it from the platforms list"],
}

def _sysexit_hints_test_impl(ctx):
    """The hint table covers the documented sysexits, and nothing else."""
    env = unittest.begin(ctx)

    # Both directions at once: nothing documented is missing, nothing
    # undocumented has crept in.
    asserts.equals(env, _DOCUMENTED_SYSEXITS, sorted(SYSEXIT_HINTS.keys()))
    for code in _DOCUMENTED_SYSEXITS:
        asserts.true(env, SYSEXIT_HINTS[code], "sysexit {} has an empty hint".format(code))

    # 83 to 87 are retired and 88 is raised only by --check, which no
    # repository rule runs: a hint would be dead code.
    for code in [83, 84, 85, 86, 87, 88]:
        asserts.false(env, code in SYSEXIT_HINTS, "sysexit {} is unreachable from a repository rule".format(code))

    # Each hint must name what lands on its code, or it misdirects the fix.
    for code, fragment in _HINT_CAUSES:
        asserts.true(env, fragment in SYSEXIT_HINTS[code], "sysexit {} hint omits '{}'".format(code, fragment))

    # The unverified route sits only on the codes where a verification failure
    # it answers lands, in the last clause, which opens with its cause.
    for code in _DOCUMENTED_SYSEXITS:
        hint = SYSEXIT_HINTS[code]
        asserts.equals(env, code in _UNVERIFIED_CODES, _UNVERIFIED_ROUTE in hint, "sysexit {}: the unverified route".format(code))
        if code not in _UNVERIFIED_CODES:
            continue
        clauses = hint.split("; ")
        route = clauses[-1]
        asserts.true(env, route.startswith(_UNVERIFIED_CODES[code] + _UNVERIFIED_ROUTE), "sysexit {}: the route is the last clause and names its cause".format(code))
        asserts.true(env, _UNVERIFIED_SCOPE in route, "sysexit {}: the route covers the whole build".format(code))
        asserts.true(env, route.endswith(_UNVERIFIED_CAVEAT), "sysexit {}: the route ends with the system-config caveat".format(code))
        asserts.equals(env, 1, hint.count(_UNVERIFIED_ROUTE), "sysexit {}: the route is said once".format(code))
        for cause in _UNRELATED_CAUSES[code]:
            asserts.true(env, cause in hint, "sysexit {}: the hint names '{}'".format(code, cause))
            asserts.false(env, cause in route, "sysexit {}: the route does not follow '{}'".format(code, cause))

    # The fix comes before the route.
    for code, fix in {69: "check network", 79: "ask the publisher to sign it"}.items():
        hint = SYSEXIT_HINTS[code]
        asserts.true(env, 0 <= hint.find(fix) and hint.find(fix) < hint.find(_UNVERIFIED_ROUTE), "sysexit {}: the fix comes before the route".format(code))

    # 77 names two causes, neither of which the opt-out answers: an OS refusal
    # and a signer the policy refuses are both met with a fix or "do not use".
    asserts.false(env, "allow_unverified" in SYSEXIT_HINTS[77], "sysexit 77: neither a permission refusal nor a signer mismatch is met with the opt-out")

    # A broken signature is reported, never answered with the opt-out.
    asserts.false(env, "allow_unverified" in SYSEXIT_HINTS[65], "sysexit 65: a signature that does not verify is not met with the opt-out")

    # A registry without the Referrers API reads as unsigned (79): verification
    # answers 79, and 82 is raised only by the write path.
    asserts.false(env, "Referrers API" in SYSEXIT_HINTS[82], "referrers_unsupported is write-path only")

    # A registry 403 is an authentication failure (80), never a permission one (77).
    asserts.false(env, "403" in SYSEXIT_HINTS[77], "a registry 403 is exit 80")
    return unittest.end(env)

run_ocx_retry_test = unittest.make(_run_ocx_retry_test_impl)

def _config_home_reads_test_impl(ctx):
    """make_ocx_env() reads only the home variables the effective no_config leaves in use."""
    env = unittest.begin(ctx)
    host = host_info("linux", "amd64")
    home_vars = ["HOME", "XDG_CONFIG_HOME", "APPDATA", "ProgramFiles"]

    closed = []
    make_ocx_env(_env_ctx(no_config = True, reads = closed), host)
    asserts.equals(env, [], [k for k in home_vars if k in closed], "no_config reads a home variable")

    opened = []
    make_ocx_env(_env_ctx(reads = opened), host)
    asserts.true(env, "XDG_CONFIG_HOME" in opened and "HOME" in opened, "the user tier reads no home variable")
    return unittest.end(env)

make_ocx_env_test = unittest.make(_make_ocx_env_test_impl)
config_home_reads_test = unittest.make(_config_home_reads_test_impl)
config_path_list_test = unittest.make(_config_path_list_test_impl)
passthrough_env_test = unittest.make(_passthrough_env_test_impl)
ambient_config_paths_test = unittest.make(_ambient_config_paths_test_impl)
config_home_env_test = unittest.make(_config_home_env_test_impl)
is_absolute_path_test = unittest.make(_is_absolute_path_test_impl)
truthy_test = unittest.make(_truthy_test_impl)
sysexit_hints_test = unittest.make(_sysexit_hints_test_impl)

def _sync_step_test_impl(ctx):
    env = unittest.begin(ctx)
    runs = []

    def ctx_with(stdout):
        # buildifier: disable=unused-variable
        def execute(argv, environment = None, timeout = None):
            runs.append(struct(argv = argv, env = environment))
            return struct(return_code = 0, stdout = stdout, stderr = "")

        return struct(execute = execute)

    ocx_env = {"OCX_HOME": "/scratch/home", "OCX_MANAGED_CONFIG": "ocx.sh/site/config:1"}

    # A configured source: the run is `config update` in the run's own environment.
    configured = sync_managed_config(ctx_with('{"status":"updated","source":"ocx.sh/site/config:1"}'), "/bin/ocx", ocx_env, False)
    asserts.true(env, configured, "a configured source")
    asserts.true(env, sync_managed_config(ctx_with('{"status":"already_current"}'), "/bin/ocx", ocx_env, False), "already_current")
    runs.pop()
    asserts.equals(env, 1, len(runs))
    asserts.equals(env, ["/bin/ocx", "--format", "json", "config", "update"], runs[0].argv)
    asserts.equals(env, ocx_env, runs[0].env, "the environment of the run it precedes")

    # Any status but not_configured is a configured source; ambient OCX_NO_CONFIG in the client environment
    # still reaches ocx, which reports not_configured.
    asserts.true(env, sync_report_configured('{"status":"already_current"}').configured)
    asserts.false(env, sync_report_configured('{"status":"not_configured"}').configured)
    asserts.equals(env, "", sync_report_configured('{"status":"updated"}').error)

    # No source: ocx exits 0 and stores nothing.
    asserts.false(env, sync_managed_config(ctx_with('{"status":"not_configured"}'), "/bin/ocx", {"OCX_HOME": "/h"}, False), "no source")
    asserts.equals(env, 2, len(runs), "the run happened")

    # no_config: no run at all, whatever the environment holds.
    for value in ["1", "true", "yes"]:
        before = len(runs)
        skipped = sync_managed_config(ctx_with('{"status":"updated"}'), "/bin/ocx", ocx_env | {"OCX_NO_CONFIG": value}, False)
        asserts.false(env, skipped, "no_config " + value)
        asserts.equals(env, before, len(runs), "no_config {}: nothing ran".format(value))

    # A falsy value does not skip the sync.
    for value in ["0", "", "false"]:
        before = len(runs)
        ran = sync_managed_config(ctx_with('{"status":"updated"}'), "/bin/ocx", ocx_env | {"OCX_NO_CONFIG": value}, False)
        asserts.true(env, ran, "OCX_NO_CONFIG='{}' still syncs".format(value))
        asserts.equals(env, before + 1, len(runs), "OCX_NO_CONFIG='{}': the sync ran".format(value))
    return unittest.end(env)

sync_step_test = unittest.make(_sync_step_test_impl)

def _sync_failure_hint_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, "OCX_MANAGED_CONFIG" in SYNC_HINT and "no_config" in SYNC_HINT, "the hint names the source and the way out")

    # A failing `config update` reaches the hint, the exit code's hint and ocx's own stderr.
    # buildifier: disable=unused-variable
    def execute(argv, environment = None, timeout = None):
        return struct(return_code = 69, stdout = "", stderr = "registry down\n")

    synced = sync_managed_config_result(struct(execute = execute), "/bin/ocx", {"OCX_HOME": "/h"}, False)
    asserts.false(env, synced.configured)
    asserts.true(env, synced.error.startswith("rules_ocx: syncing the managed config"), synced.error)
    asserts.true(env, "(exit 69)" in synced.error and "registry down" in synced.error, synced.error)
    asserts.true(env, "hint: " + SYNC_HINT in synced.error, synced.error)
    asserts.true(env, "hint: " + SYSEXIT_HINTS[69] in synced.error, synced.error)

    # The pure builder: no extra hint, no extra line.
    plain = ocx_failure_message("x", ["a"], struct(return_code = 1, stderr = "boom"))
    asserts.equals(env, "rules_ocx: x failed (exit 1): ocx a\nboom", plain)
    return unittest.end(env)

sync_failure_hint_test = unittest.make(_sync_failure_hint_test_impl)

def _sync_bad_report_test_impl(ctx):
    env = unittest.begin(ctx)

    # A zero exit with no usable report is a returned error, not a raise: the caller deletes its scratch home first.
    for text in ["", "  \n", "not json", '{"status":', "[]", '["status"]', '"x"', "null"]:
        # buildifier: disable=unused-variable
        def execute(argv, environment = None, timeout = None, text = text):
            return struct(return_code = 0, stdout = text, stderr = "")

        synced = sync_managed_config_result(struct(execute = execute), "/bin/ocx", {"OCX_HOME": "/h"}, False)
        asserts.false(env, synced.configured, repr(text))
        asserts.true(env, "printed no JSON report" in synced.error, "{}: {}".format(repr(text), synced.error))
    return unittest.end(env)

sync_bad_report_test = unittest.make(_sync_bad_report_test_impl)

def repo_utils_test_suite(name):
    """Instantiates the repo_utils pure-helper test suite.

    Args:
        name: name of the test suite target.
    """
    guards = []
    for case, expected in _GUARD_CASES.items():
        subject = "{}_guard_{}".format(name, case)
        _guard(name = subject, case = case, tags = ["manual"])
        guards.append(partial.make(
            guard_test,
            target_under_test = ":" + subject,
            expected = expected,
        ))

    unittest.suite(
        name,
        run_ocx_retry_test,
        make_ocx_env_test,
        config_home_reads_test,
        config_path_list_test,
        passthrough_env_test,
        ambient_config_paths_test,
        config_home_env_test,
        is_absolute_path_test,
        truthy_test,
        sysexit_hints_test,
        sync_step_test,
        sync_failure_hint_test,
        sync_bad_report_test,
        *guards
    )
