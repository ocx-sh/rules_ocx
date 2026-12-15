# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Pinned default ocx CLI version.

`ocx vendor`, whose manifest rules_ocx reads, is experimental in ocx 0.7.x:
any 0.7.x release may change it. rules_ocx therefore pins an exact version and
is tested against exactly that version. Bump deliberately, together with
dist/dist.json.
`MIN_OCX_VERSION` is the lowest ocx version rules_ocx supports.
"""

load("@bazel_skylib//lib:versions.bzl", "versions")

visibility(["//ocx", "//ocx/tests"])

DEFAULT_OCX_VERSION = "0.6.6"

# The floor: the lowest ocx version rules_ocx supports; it reads the manifest
# (schema version 1) that `ocx vendor` writes. The one constant every message and
# docstring derives from. Checked by min_version_error() before any download and
# on a locally supplied binary.
MIN_OCX_VERSION = "0.7.0"

MIN_OCX_VERSION_MSG = (
    "rules_ocx: ocx.download(version = \"{version}\") " +
    "requires ocx {min} or newer. Fix: version = \"{min}\" or newer."
)

# Appended when the failing version is the shipped default: until an ocx release
# carries `ocx vendor`, dist/dist.json lists no row and the default is below the floor.
NO_SUPPORTED_RELEASE_NOTE = (
    "\nNo ocx release at or above the floor is listed in dist/dist.json yet. " +
    "Until one is published, set OCX_INSTALL_BINARY and OCX_INSTALL_BINARY_SHA256 to a build that has `ocx vendor`."
)

LOCAL_BINARY_UNREADABLE_MSG = (
    "rules_ocx: OCX_INSTALL_BINARY did not report a version (`ocx version` printed {out}); " +
    "rules_ocx needs ocx {min} or newer."
)

# `ocx version` exits non-zero when ocx refuses its own environment (exit 78
# names the variable) or cannot run; its stderr says which.
LOCAL_BINARY_FAILED_MSG = (
    "rules_ocx: OCX_INSTALL_BINARY failed to run `ocx version` (exit {code}): {err}"
)

LOCAL_BINARY_BELOW_FLOOR_MSG = (
    "rules_ocx: OCX_INSTALL_BINARY is ocx {version}; rules_ocx needs ocx {min} or newer."
)

# A version that is not dotted numerals never reaches the floor comparison:
# skylib reads a non-numeric leader as a dev build (above every release) and
# crashes on an empty component, and the floor message would misdiagnose a
# spelling problem as an out-of-date pin.
MALFORMED_OCX_VERSION_MSG = (
    "rules_ocx: ocx.download(version = \"{version}\") is not a dotted-numeric " +
    "version like \"{min}\" — no `v` prefix."
)

def _core(version):
    """The numeric core of a version: `0.7.0` of `0.7.0-pr784+2026`, "" when it is not dotted.

    A single integer or a date (`2026-11-26` has the core `2026`) is not a version.
    """
    core = version.split("+")[0].split("-")[0]
    if "." not in core or not all([part.isdigit() for part in core.split(".")]):
        return ""
    return core

def min_version_error(version, floor = MIN_OCX_VERSION):
    """Checks a version against MIN_OCX_VERSION on its numeric core.

    A pre-release or build suffix (`0.7.0-pr784+2026`) is ignored, so a
    pre-release of the floor version passes.

    Args:
        version: ocx version, from ocx.download(version = …) or from `ocx version`.
        floor: the lowest accepted version; tests pass their own.

    Returns:
        "" when version satisfies the floor, else MALFORMED_OCX_VERSION_MSG
        (not dotted numerals) or MIN_OCX_VERSION_MSG, formatted with the
        requested version.
    """
    core = _core(version)
    if not core:
        return MALFORMED_OCX_VERSION_MSG.format(version = version, min = floor)
    if versions.is_at_least(floor, core):
        return ""
    return MIN_OCX_VERSION_MSG.format(version = version, min = floor)

def local_binary_version_error(return_code, stdout, stderr):
    """Checks what a locally supplied binary printed for `ocx version`.

    The version is the first word that starts with dotted numerals: the bare
    `0.7.0-pr784+2026` of ocx itself, or `9.9.9-fake` after a leading name. A
    non-zero exit is reported with its exit code and standard error.

    Args:
        return_code: exit code of `ocx version`.
        stdout: its standard output.
        stderr: its standard error.

    Returns:
        "" when the binary satisfies the floor, else the message to fail with.
    """
    version = ""
    for word in stdout.replace("\t", " ").replace("\r", " ").replace("\n", " ").split(" "):
        if word and _core(word):
            version = word
            break
    if return_code != 0:
        return LOCAL_BINARY_FAILED_MSG.format(code = return_code, err = stderr.strip()[:500] or "no output on stderr")
    if not version:
        return LOCAL_BINARY_UNREADABLE_MSG.format(out = repr(stdout.strip()[:80]), min = MIN_OCX_VERSION)
    if versions.is_at_least(MIN_OCX_VERSION, _core(version)):
        return ""
    return LOCAL_BINARY_BELOW_FLOOR_MSG.format(version = version, min = MIN_OCX_VERSION)
