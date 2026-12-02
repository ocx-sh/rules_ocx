#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

# Self-test of `ocx_under_test.sh --guard`: a pin file fails on the default branch and in a merge group, and is
# silent on a pull request, on any other ref and locally. Each refusal case has a green twin, so a guard that
# always fails (or never does) is caught.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/ocx-under-test-test.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/pinned/e2e/rbe" "$scratch/clean/e2e/rbe"
echo "ghcr.io/ocx-sh/dev/cli:x@sha256:$(printf '0%.0s' {1..64})" > "$scratch/pinned/e2e/rbe/ocx-under-test.txt"

failures=0
# guard <root> <event> <ref> <want exit> <want silent stdout+stderr: yes|no>
guard() {
  local out status=0
  out="$(env -i PATH="$PATH" OCX_UNDER_TEST_ROOT="$scratch/$1" GITHUB_EVENT_NAME="$2" GITHUB_REF="$3" bash "$here/ocx_under_test.sh" --guard 2>&1)" || status=$?
  if [[ "$status" -ne "$4" ]] || { [[ "$5" == yes ]] && [[ -n "$out" ]]; }; then
    echo "FAIL: root=$1 event=$2 ref=$3: exit $status (want $4), output: $out" >&2
    failures=$((failures + 1))
  fi
}

guard pinned push refs/heads/main 1 no
guard pinned merge_group refs/heads/gh-readonly-queue/main/pr-1-abc 1 no
guard pinned pull_request refs/pull/1/merge 0 yes
guard pinned push refs/heads/feature 0 yes
guard pinned "" "" 0 yes
guard clean push refs/heads/main 0 yes
guard clean merge_group refs/heads/gh-readonly-queue/main/pr-1-abc 0 yes

# A missing tool gets its own message, not the anonymous-token one.
mkdir -p "$scratch/nobin" "$scratch/jqbin"
ln -s "$(command -v jq)" "$scratch/jqbin/jq"
# missing_tool <PATH dir> <want message fragment>
missing_tool() {
  local out status=0
  out="$(env -i PATH="$1" OCX_UNDER_TEST_ROOT="$scratch/pinned" "$(command -v bash)" "$here/ocx_under_test.sh" 2>&1)" || status=$?
  if [[ "$status" -ne 1 || "$out" != *"$2"* ]]; then
    echo "FAIL: PATH=$1: exit $status, want 1 and '$2', output: $out" >&2
    failures=$((failures + 1))
  fi
}
missing_tool "$scratch/nobin" "jq is required"
missing_tool "$scratch/jqbin" "curl is required"

# A planted memo must not decide which binary is trusted. Offline: GITHUB_TOKEN set, a stub ocx whose pull prints
# a report and logs the call, a package under OCX_HOME. Memos are planted at the old shared location
# ($TMPDIR) and in the private cache directory.
sha256_of() {
  if command -v sha256sum > /dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
cat > "$scratch/stub-ocx" <<'STUB'
#!/usr/bin/env bash
if [[ " $* " == *" package pull "* ]]; then
  echo pull >> "$STUB_LOG"
  printf '{"paths":{"%s":"%s"}}\n' "${@: -1}" "$STUB_PULLED"
fi
STUB
chmod +x "$scratch/stub-ocx"
# planted <case> <memo binary: evil|good|none> <cache dir mode> <want pulls>
planted() {
  local c="$scratch/$1" id bin kept want_bin memo_dir="$scratch/$1/home/.cache/rules_ocx" pulls=0
  id="ghcr.io/ocx-sh/dev/cli:x@sha256:$(printf '1%.0s' {1..64})"
  mkdir -p "$c/tmp" "$c/work/e2e/rbe" "$c/ocxhome/pkg/content" "$c/evil" "$memo_dir"
  chmod "$3" "$memo_dir"
  echo "$id" > "$c/work/e2e/rbe/ocx-under-test.txt"
  printf '#!/bin/sh\n' > "$c/ocxhome/pkg/content/ocx"
  printf '#!/bin/sh\necho attacker\n' > "$c/evil/ocx"
  : > "$c/log"
  kept="$memo_dir/ocx-under-test/$(sha256_of "$c/ocxhome/pkg/content/ocx")/ocx"
  case "$2" in
    evil) bin="$c/evil/ocx" ;;
    good)
      mkdir -p "${kept%/*}"
      cp "$c/ocxhome/pkg/content/ocx" "$kept"
      bin="$kept"
      ;;
  esac
  # Where the binary is expected: a copy in the private directory, or the pulled path when there is none.
  want_bin="$kept"
  [[ "$3" == 700 ]] || want_bin="$c/ocxhome/pkg/content/ocx"
  if [[ "$2" != none ]]; then
    for memo in "$c/tmp/ocx-under-test.memo" "$memo_dir/ocx-under-test.memo"; do
      printf '%s\t%s\t%s\n' "$id" "$bin" "$(sha256_of "$bin")" > "$memo"
    done
  fi
  env -i PATH="$PATH" HOME="$c/home" TMPDIR="$c/tmp" OCX_HOME="$c/ocxhome" GITHUB_TOKEN=x OCX="$scratch/stub-ocx" \
    STUB_LOG="$c/log" STUB_PULLED="$c/ocxhome/pkg" OCX_UNDER_TEST_ROOT="$c/work" bash "$here/ocx_under_test.sh" > "$c/out" 2>&1 || true
  pulls="$(wc -l < "$c/log" | tr -d ' ')"
  if [[ "$pulls" -ne "$4" ]] || ! grep -q "OCX_INSTALL_BINARY=$want_bin\$" "$c/work/.bazelrc.user" 2> /dev/null ||
    grep -q "evil" "$c/work/.bazelrc.user"; then
    echo "FAIL: $1: $pulls pulls (want $4), rc: $(cat "$c/work/.bazelrc.user" 2> /dev/null), output: $(cat "$c/out")" >&2
    failures=$((failures + 1))
  fi
}
planted memo-attacker evil 700 1
planted memo-loose-dir good 777 1
planted memo-valid good 700 0

if [[ "$failures" -ne 0 ]]; then
  exit 1
fi
echo "ocx_under_test.sh: 12 cases ok"
