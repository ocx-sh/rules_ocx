#!/usr/bin/env bash
# Linux only (sha256sum, a local zot on a free port of 127.0.0.1).
# Site patches in a vendored tool: the tool, a companion and a managed config that patches the tool sit in a local
# registry; each case builds an action that runs the vendored tool and reads what it prints.
#
# Env: OCX_INSTALL_BINARY + OCX_INSTALL_BINARY_SHA256 (the ocx under test: 0.7.0 with --vendor-patches; it also
#      stages the fixtures; when unset, read from the .bazelrc.user that scripts/ocx_under_test.sh writes). With no
#      override the module runs against the ruleset's default ocx (dist/dist.json) and the fixtures are staged with
#      the ocx on PATH (or OCX); a default without the patch flags makes this module red, which is the signal.
#      ZOT (zot binary; default: zot on PATH, else `ocx package exec` of the zot of the test group),
#      OCX (the ocx that runs it), OCX_E2E_OUTPUT_USER_ROOT (Bazel output_user_root; default: a temp dir),
#      BAZEL (default: bazel).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bazel_bin="${BAZEL:-bazel}"
# The zot of the ocx test group (ocx.sh/project-zot/zot), pulled by `ocx package exec` when ZOT is unset and no zot is on PATH.
zot_ref=ocx.sh/project-zot/zot:2.1.21
# A free port from the kernel, so two runs on one host do not collide.
port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
registry="127.0.0.1:$port"
work="$(mktemp -d)"
zot_pid=""
cleanup() {
  if [[ -n "$zot_pid" ]]; then
    # zot runs in its own session (setsid), so its pid is the process group id: kill the group, not just a wrapper.
    kill -- "-$zot_pid" 2> /dev/null || true
    wait "$zot_pid" 2> /dev/null || true
  fi
  for dir in . with_config; do
    (cd "$here/$dir" && "$bazel_bin" --nohome_rc --nosystem_rc --output_user_root="$root" shutdown > /dev/null 2>&1) || true
  done
  rm -rf "$work"
}
trap cleanup EXIT
root="${OCX_E2E_OUTPUT_USER_ROOT:-$work/bazel}"

fail() {
  echo "RED: $*" >&2
  exit 1
}

# Every case reports through green, so a removed case turns the final count red.
greens=0
green() {
  echo "GREEN: $*"
  greens=$((greens + 1))
}

rc_value() { { sed -n "s/^common --repo_env=$1=//p" "$here/.bazelrc.user" 2> /dev/null || true; } | tail -n 1; }
OCX_INSTALL_BINARY="${OCX_INSTALL_BINARY:-$(rc_value OCX_INSTALL_BINARY)}"
OCX_INSTALL_BINARY_SHA256="${OCX_INSTALL_BINARY_SHA256:-$(rc_value OCX_INSTALL_BINARY_SHA256)}"
# The fixtures are published for the host platform, and the module requests the same one.
case "$(uname -m)" in
  aarch64 | arm64) platform=linux/arm64 ;;
  *) platform=linux/amd64 ;;
esac
# The module names the registry by address, so run a copy with this run's port and the repository root as an
# absolute path (the copy has no `../..`).
repo="$(cd "$here/../.." && pwd)"
mkdir "$work/module"
(cd "$here" && tar -c --exclude='bazel-*' --exclude=MODULE.bazel.lock .) | tar -x -C "$work/module"
for file in MODULE.bazel with_config/MODULE.bazel with_config/requires_managed.toml; do
  sed -i.bak -e "s#127\.0\.0\.1:5077#$registry#g" -e "s#path = \"\(\.\./\)*\.\.\"#path = \"$repo\"#" -e "s#linux/amd64#$platform#g" "$work/module/$file"
  rm -f "$work/module/$file.bak"
done
here="$work/module"
# The override is a pair: one half alone is a mistake, not "no override".
[[ -n "$OCX_INSTALL_BINARY" && -n "$OCX_INSTALL_BINARY_SHA256" || -z "$OCX_INSTALL_BINARY$OCX_INSTALL_BINARY_SHA256" ]] || fail "set OCX_INSTALL_BINARY and OCX_INSTALL_BINARY_SHA256 together or neither"
if [[ -n "${ZOT:-}" ]]; then
  zot_cmd=("$ZOT")
elif command -v zot > /dev/null; then
  zot_cmd=(zot)
else
  zot_cmd=("${OCX:-ocx}" package exec "$zot_ref" -- zot)
fi
bazel_override=()
if [[ -n "$OCX_INSTALL_BINARY" ]]; then
  ocx="$OCX_INSTALL_BINARY"
  bazel_override=(--repo_env=OCX_INSTALL_BINARY="$OCX_INSTALL_BINARY" --repo_env=OCX_INSTALL_BINARY_SHA256="$OCX_INSTALL_BINARY_SHA256")
else
  ocx="${OCX:-ocx}"
  echo "no ocx override: the module uses the ruleset's default ocx; fixtures are staged with $("$ocx" version 2>&1 | head -n 1)"
fi

# --- the registry ---
cat > "$work/zot.json" << JSON
{"distSpecVersion":"1.1.0","storage":{"rootDirectory":"$work/zot"},"http":{"address":"127.0.0.1","port":"$port"},"log":{"level":"warn"}}
JSON
setsid "${zot_cmd[@]}" serve "$work/zot.json" > "$work/zot.log" 2>&1 &
zot_pid=$!
for _ in $(seq 50); do
  curl -fsS "http://$registry/v2/" > /dev/null 2>&1 && break
  kill -0 "$zot_pid" 2> /dev/null || fail "zot exited: $(cat "$work/zot.log")"
  sleep 0.2
done
curl -fsS "http://$registry/v2/" > /dev/null || fail "zot did not come up on $registry"

# --- the fixtures, pushed with the ocx under test into a scratch home ---
export OCX_INSECURE_REGISTRIES="$registry"
stage() (
  export OCX_HOME="$work/stage-home" HOME="$work/stage-user" OCX_NO_CONFIG=1
  mkdir -p "$HOME" "$work/fx"
  cd "$work/fx"
  mkdir -p tool/bin companion/share
  # The tool prints the variable the companion adds, and the file the companion's path leads to.
  # shellcheck disable=SC2016 # the probe's own shell expands these
  printf '#!/bin/sh\necho "PATCH_COMPANION=${PATCH_COMPANION:-absent}"\n[ -z "${PATCH_COMPANION_SHARE:-}" ] || cat "$PATCH_COMPANION_SHARE/companion.txt"\n' > tool/bin/probe
  chmod +x tool/bin/probe
  echo "companion-share" > companion/share/companion.txt
  # shellcheck disable=SC2016 # `${installPath}` is ocx's, not this shell's
  echo '{"type":"bundle","version":1,"env":[{"key":"PATH","type":"path","value":"${installPath}/bin","visibility":"public"}],"binaries":["probe"]}' > tool.json
  # shellcheck disable=SC2016 # `${installPath}` is ocx's, not this shell's
  echo '{"type":"bundle","version":1,"env":[{"key":"PATCH_COMPANION","type":"constant","value":"present","visibility":"public"},{"key":"PATCH_COMPANION_SHARE","type":"constant","value":"${installPath}/share","visibility":"public"}]}' > companion.json
  for name in tool companion; do
    "$ocx" package create -m "$name.json" -o "$name.tar.xz" -p "$platform" "$name" > /dev/null 2>&1
    "$ocx" package push -p "$platform" -m "$name-metadata.json" --cascade -i "$registry/patches/$name:1.0.0" "$name.tar.xz" > /dev/null 2>&1
  done
  cat > rules.toml << TOML
api = 1

[[rule]]
name = "site"
packages = ["$registry/patches/companion:1.0.0"]
[[rule.when]]
on = "package:identifier"
match = "glob"
values = "*/patches/tool"
TOML
  "$ocx" patch push -i "$registry/patches/rules:1.0.0" rules.toml > /dev/null 2>&1
  printf '[patches]\nsources = ["%s/patches/rules:1.0.0"]\n' "$registry" > managed.toml
  "$ocx" config push -i "$registry/patches/managed:1.0.0" managed.toml > /dev/null 2>&1
)
stage || fail "staging the fixtures failed"
managed="$registry/patches/managed:1.0.0"

# --- the cases ---
# $1 module directory, then bazel arguments; a case's own --repo_env flags follow the target.
bz() {
  local dir="$1"
  shift
  (cd "$here/$dir" && "$bazel_bin" --nohome_rc --nosystem_rc --output_user_root="$root" "$@" \
    --color=no --curses=no --noshow_progress --lockfile_mode=off \
    ${bazel_override[@]+"${bazel_override[@]}"}) > "$work/bazel.log" 2>&1 || {
    cat "$work/bazel.log"
    return 1
  }
}
# A bazel run that must fail: sets $out to its output.
bz_fails() {
  if bz "$@" > "$work/fails.log" 2>&1; then
    fail "the build succeeded: $*"
  fi
  out="$(cat "$work/fails.log")"
}
out_of() { # module directory, output file
  echo "$(cd "$here/$1" && "$bazel_bin" --nohome_rc --nosystem_rc --output_user_root="$root" info bazel-bin)/$2"
}
patched=(--repo_env=OCX_VENDOR_PATCHES=1 --repo_env=OCX_MANAGED_CONFIG="$managed")

echo "--- a. nothing set: the unpatched tree"
bz . build //:probe_auto
grep -qx "PATCH_COMPANION=absent" "$(out_of . probe_auto.txt)" || fail "a: expected an unpatched tool: $(cat "$(out_of . probe_auto.txt)")"
green "a. unpatched without a switch and without an address"

echo "--- e. the variable and the address change between two builds: a new fetch, no manual step"
bz . build //:probe_auto "${patched[@]}"
grep -qx "PATCH_COMPANION=present" "$(out_of . probe_auto.txt)" || fail "e/b: expected the patched variable: $(cat "$(out_of . probe_auto.txt)")"
grep -qx "companion-share" "$(out_of . probe_auto.txt)" || fail "b: the companion's path did not reach the tool"
green "b. variable and address patch the tool, with the companion's path (S-005)"
green "e. the output flipped from a. to b. with no clean or sync (S-008)"

echo "--- c. patches = off with the same environment"
bz . build //:probe_off "${patched[@]}"
grep -qx "PATCH_COMPANION=absent" "$(out_of . probe_off.txt)" || fail "c: expected an unpatched tool: $(cat "$(out_of . probe_off.txt)")"
green "c. patches = off keeps the patches out (S-006)"

echo "--- d. patches = on with no address and no patch configuration"
bz . build //:probe_on
grep -qx "PATCH_COMPANION=absent" "$(out_of . probe_on.txt)" || fail "d: expected an unpatched tool: $(cat "$(out_of . probe_on.txt)")"
green "d. patches = on builds an unpatched tree when nothing is configured (S-007)"

echo "--- g. an address that cannot be fetched"
bz_fails . build //:probe_auto --repo_env=OCX_VENDOR_PATCHES=1 --repo_env=OCX_MANAGED_CONFIG="$registry/patches/missing:1.0.0"
grep -q "OCX_MANAGED_CONFIG" <<<"$out" || fail "g: the failure does not name OCX_MANAGED_CONFIG: $out"
green "g. an unfetchable address fails and names OCX_MANAGED_CONFIG (S-005, error case)"

echo "--- f. a config file that requires a managed source"
bz_fails with_config build //:probe --repo_env=OCX_VENDOR_PATCHES=1
grep -q "OCX_MANAGED_CONFIG" <<<"$out" || fail "f: the failure does not name OCX_MANAGED_CONFIG: $out"
green "f. without the address the required config fails and names OCX_MANAGED_CONFIG"
# A module extension that failed stays failed until the server restarts: it reads no environment variable (AGENTS.md
# invariant 3), so supplying the address does not evaluate it again.
(cd "$here/with_config" && "$bazel_bin" --nohome_rc --nosystem_rc --output_user_root="$root" shutdown > /dev/null 2>&1)
bz with_config build //:probe --repo_env=OCX_VENDOR_PATCHES=1 --repo_env=OCX_MANAGED_CONFIG="$managed"
grep -qx "PATCH_COMPANION=present" "$(out_of with_config probe.txt)" || fail "f: expected the patched variable: $(cat "$(out_of with_config probe.txt)")"
green "f. with the address the required config builds from module resolution on and patches the tool (S-005)"

expected_greens=8
[[ "$greens" -eq "$expected_greens" ]] || fail "expected $expected_greens GREEN cases, got $greens"
