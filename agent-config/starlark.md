# Starlark style & structure

- Public API surface is `//ocx:defs.bzl` (rules/macros) and
  `//ocx:extensions.bzl` (the `ocx` module extension). Everything else lives
  under `ocx/private/` and is not loadable by consumers.
- Every public symbol carries a docstring — stardoc renders `docs/` from
  them; `bazel test //docs/...` fails when committed docs drift
  (`bazel run //docs:update` regenerates).
- buildifier clean (`task format` / CI check). Attribute docs on every attr.
- Repository rules own all host/env interaction: `repository_ctx.getenv`
  for every env var consulted (Bazel tracks invalidation), `watch()` labels
  they read. Module extension impls read `module_ctx.os`, the tag's `ocx.lock`,
  the files of an index snapshot, the `OCX_INSTALL_*` variables and
  `RULES_OCX_UPDATE`, download ocx and run `ocx vendor --manifest-only`, only
  to compute facts that miss; nothing else (AGENTS.md invariant 3).
- The one ocx document rules_ocx parses is `manifest.json`, which `ocx vendor`
  writes, schema 1: the inspect report plus a `vendor` object (AGENTS.md
  invariant 1). Files are found by a `readdir` walk, never from a manifest
  list. Never parse plain-text output, never read OCX_HOME layout directly.
  The one plain-text read is the version `ocx version` prints for an
  `OCX_INSTALL_BINARY` build (`local_binary_version_error`).
- Hand-constructed config tiers, the one exception to the CLI-only rule:
  `ambient_config_paths()` builds the paths of the config files ocx loads and
  the repository rules watch. The system file (`/etc/ocx/config.toml` on
  Linux and macOS, `%ProgramFiles%\ocx\config.toml` on Windows, falling back
  to `C:\Program Files` when `ProgramFiles` is unset, empty or POSIX-absolute)
  stays in the set under `no_config`, because ocx still loads it and applies
  the sections it locks. The user file (`$XDG_CONFIG_HOME` when absolute, else
  `~/.config`; `~/Library/Application Support` on macOS; `%APPDATA%` on
  Windows) is dropped under `no_config`. The `$OCX_HOME` tiers are not
  constructed: fetch runs use a scratch `OCX_HOME`, which never holds a config
  file. ocx has no read-only command that reports these paths, so they are
  unavoidably hard-coded — and the watch fails *open*: relocate a file
  upstream and it silently covers nothing, with no error. Re-verify the
  layout on every ocx bump (the `update-dist` skill lists it).
  No Sigstore trust-root path is constructed: a build pins a root in a
  `[sigstore."<host>"]` table of the `config` file, which reaches ocx by path.
- One more hard-coded upstream convention, outside the CLI entirely:
  `manifest_sha256()` reads the digest out of a `dist/<sha256>.json` manifest
  name — the self-verifying form www-setup publishes (`dist_pin_digest` in
  its `src/install.sh`). It is the *last path segment* that must be
  `<64 lowercase hex>.json`; no `dist/` parent is required, so a mirror may
  serve it from any directory. It fails open too: any other name downloads
  unverified. Same re-verify list.
- Errors: map ocx sysexits to fail() with the user-fixable command, e.g.
  exit 65 → "ocx.lock is stale — run `ocx lock` and commit the result".
- A guard test written with `analysistest`'s `expect_failure` can pass
  vacuously: a Starlark failure carries a traceback that echoes each
  frame's *source line*, so an expected fragment which also appears in the
  test's own call site matches the echo rather than the guard's message.
  Hold the fragment in a constant the call site cannot spell, and confirm
  the test fails when the guard is removed — a guard test that has never
  been seen red is not evidence.
