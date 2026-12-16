# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""Unit tests for local_binary_request in ocx/private/download.bzl."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//ocx/private:download.bzl", "fetch_ocx_binary", "local_binary_request")

_HASH = "a" * 64

def _both_empty_test_impl(ctx):
    env = unittest.begin(ctx)
    r = local_binary_request("", "")
    asserts.equals(env, "", r.url)
    asserts.equals(env, "", r.error)
    return unittest.end(env)

both_empty_test = unittest.make(_both_empty_test_impl)

def _path_without_hash_test_impl(ctx):
    env = unittest.begin(ctx)
    r = local_binary_request("/tmp/ocx", "")
    asserts.true(env, "OCX_INSTALL_BINARY_SHA256" in r.error, r.error)
    asserts.equals(env, "", r.url)
    return unittest.end(env)

path_without_hash_test = unittest.make(_path_without_hash_test_impl)

def _hash_without_path_test_impl(ctx):
    env = unittest.begin(ctx)
    r = local_binary_request("", _HASH)
    asserts.true(env, "OCX_INSTALL_BINARY" in r.error, r.error)
    asserts.equals(env, "", r.url)
    return unittest.end(env)

hash_without_path_test = unittest.make(_hash_without_path_test_impl)

def _bad_hash_test_impl(ctx):
    env = unittest.begin(ctx)
    for bad in ["abc", "A" * 64, "g" * 64, "a" * 65]:
        r = local_binary_request("/tmp/ocx", bad)
        asserts.true(env, "64 lowercase hex" in r.error, "{}: {}".format(bad, r.error))
        asserts.equals(env, "", r.url)
    return unittest.end(env)

bad_hash_test = unittest.make(_bad_hash_test_impl)

def _posix_path_test_impl(ctx):
    env = unittest.begin(ctx)
    r = local_binary_request("/home/u/ocx", _HASH)
    asserts.equals(env, "file:///home/u/ocx", r.url)
    asserts.equals(env, _HASH, r.sha256)
    asserts.equals(env, "", r.error)
    return unittest.end(env)

posix_path_test = unittest.make(_posix_path_test_impl)

def _windows_path_test_impl(ctx):
    env = unittest.begin(ctx)
    r = local_binary_request("C:\\Users\\u\\ocx.exe", _HASH)
    asserts.equals(env, "file:///C:/Users/u/ocx.exe", r.url)
    asserts.equals(env, "", r.error)
    return unittest.end(env)

windows_path_test = unittest.make(_windows_path_test_impl)

def _relative_path_test_impl(ctx):
    env = unittest.begin(ctx)
    r = local_binary_request("bin/ocx", _HASH)
    asserts.true(env, "absolute" in r.error, r.error)
    asserts.equals(env, "", r.url)
    return unittest.end(env)

relative_path_test = unittest.make(_relative_path_test_impl)

def _unsafe_path_test_impl(ctx):
    env = unittest.begin(ctx)
    for bad in ["/tmp/my ocx", "/tmp/50%/ocx", "/tmp/a#b/ocx", "/tmp/a?b/ocx", "C:\\my dir\\ocx.exe"]:
        r = local_binary_request(bad, _HASH)
        asserts.true(env, "must not contain" in r.error, "{}: {}".format(bad, r.error))
        asserts.equals(env, "", r.url)
    return unittest.end(env)

unsafe_path_test = unittest.make(_unsafe_path_test_impl)

def _unc_path_test_impl(ctx):
    env = unittest.begin(ctx)
    for bad in ["\\\\host\\share\\ocx.exe", "//host/share/ocx.exe"]:
        r = local_binary_request(bad, _HASH)
        asserts.true(env, "UNC" in r.error, "{}: {}".format(bad, r.error))
        asserts.equals(env, "", r.url)
    return unittest.end(env)

unc_path_test = unittest.make(_unc_path_test_impl)

def _control_and_non_ascii_path_test_impl(ctx):
    env = unittest.begin(ctx)
    for bad in ["/tmp/a\nb/ocx", "/tmp/a\rb/ocx", "/tmp/a\tb/ocx", "/tmp/a\000b/ocx", "/tmp/a\177b/ocx", "/tmp/café/ocx", "C:\\café\\ocx.exe", "/tmp/a|b/ocx", "/tmp/a<b/ocx", "/tmp/a\"b/ocx", "/tmp/a{b}/ocx", "/tmp/a[b]/ocx", "/tmp/a^b/ocx", "/tmp/a`b/ocx"]:
        r = local_binary_request(bad, _HASH)
        asserts.true(env, "must not contain" in r.error, "{}: {}".format(repr(bad), r.error))
        asserts.equals(env, "", r.url, repr(bad))
    asserts.equals(env, "", local_binary_request("/opt/ocx-1.2_x+y@z/ocx", _HASH).error)
    return unittest.end(env)

control_and_non_ascii_path_test = unittest.make(_control_and_non_ascii_path_test_impl)

def _local_binary_ctx(deleted, with_delete, version = struct(return_code = 0, stdout = "0.7.0\n", stderr = "")):
    env = {"OCX_INSTALL_BINARY": "/home/u/ocx", "OCX_INSTALL_BINARY_SHA256": _HASH}
    fields = {
        "download": lambda *_args, **_kwargs: None,
        "execute": lambda *_args, **_kwargs: version,
        "getenv": lambda name: env.get(name),
        "os": struct(name = "linux", arch = "amd64"),
        "path": lambda p: "/work/" + p,
    }
    if with_delete:
        fields["delete"] = lambda p: deleted.append(p)
    return struct(**fields)

def _local_binary_scratch_home_test_impl(ctx):
    env = unittest.begin(ctx)
    deleted = []
    path = fetch_ocx_binary(_local_binary_ctx(deleted, True), "0.7.0")
    asserts.equals(env, "/work/local/ocx", path)
    asserts.equals(env, ["/work/local_version_home"], deleted, "the scratch OCX_HOME is deleted after the run")
    asserts.equals(env, "/work/local/ocx", fetch_ocx_binary(_local_binary_ctx([], False), "0.7.0"), "a module_ctx has no delete")
    return unittest.end(env)

local_binary_scratch_home_test = unittest.make(_local_binary_scratch_home_test_impl)

# What `ocx version` printed on stderr when it refused its environment.
_REFUSED = "error: environment variable 'OCX_JOBS' has an invalid value; accepted: a non-negative integer"

def _failing_version_impl(_ctx):
    version = struct(return_code = 78, stdout = "", stderr = _REFUSED + "\n")
    fetch_ocx_binary(_local_binary_ctx([], True, version), "0.7.0")
    return []

_failing_version = rule(implementation = _failing_version_impl)

def _failing_version_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "failed to run `ocx version` (exit 78): " + _REFUSED)
    return analysistest.end(env)

failing_version_test = analysistest.make(_failing_version_test_impl, expect_failure = True)

def download_test_suite(name):
    """Instantiates the local_binary_request suite.

    Args:
        name: name of the test suite target.
    """
    subject = name + "_failing_version"
    _failing_version(name = subject, tags = ["manual"])
    unittest.suite(
        name,
        both_empty_test,
        path_without_hash_test,
        hash_without_path_test,
        bad_hash_test,
        posix_path_test,
        windows_path_test,
        relative_path_test,
        unsafe_path_test,
        unc_path_test,
        control_and_non_ascii_path_test,
        local_binary_scratch_home_test,
        partial.make(failing_version_test, target_under_test = ":" + subject),
    )
