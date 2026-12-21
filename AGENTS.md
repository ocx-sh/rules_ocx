# rules_ocx (bazel-ocx)

Bazel module extension + repository rules provisioning tools via the OCX
package manager (https://ocx.sh, source at `../ocx`). Supports ocx 0.7.0 and
newer only.

## Architecture (load-bearing)

- **One extension** `//ocx:extensions.bzl%ocx`, tag classes `download`
  (root-only), `project` (root-only), `package`, `policy` (root-only, at most
  one). Each `project`/`package` tag yields one hub repository named by the tag
  and one set repository per entry of its `platforms` (`<name>_<slug>`).
- **Vendor, not launch.** A set repository runs
  `ocx vendor -o <repo>/.vendor_out -p <platform> --symlink-mode skip --hardlink-mode copy [-g …] [names…]`
  (`ocx package vendor` for the package tier), moves every top-level entry
  (`manifest.json`, `l/`, `p/<HEX16>/{c,e}`) into the repository, finds the
  files by an iterative `readdir` walk of `l/` and `p/` (no file list is read
  from the manifest) and generates one `BUILD.bazel`. Launcher and record
  paths come from `vendor.launchers`, symlinks from
  `vendor.packages[].symlinks`; rules_ocx derives no file name. Tools run through
  the native launcher and its `.launch` record that ocx writes: no ocx, no
  `OCX_HOME`, no network at action time, so the tree runs under remote
  execution. The launcher finds its root through the runfiles tree, then the
  runfiles manifest, so a Windows build needs no `--enable_runfiles`; this
  repository's root `.bazelrc` keeps it for its own `sh_test`s. Reserved names
  (`BUILD`, `WORKSPACE`, …, matched case-insensitively) inside a package are
  found by the same walk, moved to `_ocx_reserved/<n>` and declared back at their path.
- **Facts.** What the hub needs before any set is fetched (tool names and
  kinds per platform) is a *fact* stored in
  `MODULE.bazel.lock`, keyed by the tag and checked against the tag's inputs
  (`ocx/private/facts.bzl`). A hit runs no ocx and makes no request; a miss runs
  `ocx vendor --manifest-only` once per platform. A fact of kind `index` tracks its
  snapshot by walking the `--index` directory and recording each file's length
  and Starlark's 32-bit `hash()`, so a changed file is a miss up to a hash
  collision (`.agents/adr/adr_0003_package_locking.md`, § Fact key and value).
  ocx completes a published snapshot's derived catalog (`<registry>/c/index.json`)
  during a resolve. The extension takes one watched walk per snapshot directory
  and every declaration of it decides on that walk; each missed declaration then
  records one unwatched walk taken after the last resolve of the evaluation, so
  declarations that share a directory record the same state. A checkout without
  the catalog costs one ocx run per declaration and then matches the lock, and
  the snapshot is committed whole, as ocx leaves it.
  A declared platform without a build surfaces ocx's text from that run, which
  names the platform: exit 78 (`no_host_platform_manifest`) for a project, exit
  79 (`package_not_found`) for a package. Every set repository
  cross-checks its real manifest against the fact (platform, tools and, where
  the fact records one, the root digest) and fails naming the fix for its kind
  (`bazel mod deps --lockfile_mode=update`; `bazel run @<hub>//:update` for an
  `index`). A fact value carries `"v": 1`; a stored value of another version or
  shape is a miss.
  A fact covers the `ocx.lock` text, not `ocx.toml`, `config`, `no_config`, the
  policy or the ocx version, and the toml is read on a miss only. The set
  repository watches `ocx.toml` and `ocx.lock`, so a toml edit that changes
  `[tools]` or `[group.*.tools]` without `ocx lock` keeps the fact hit and
  fails at the set fetch with ocx's exit 65 (`lock_stale`, hint `ocx lock`);
  `[env]` and `[package]` edits keep the lock current. Verification runs at
  every set fetch, so a fact computed under `allow_unverified` decides only
  the tool names.
- **Update targets.** Each tag has a kind: `project`, `pinned` (digest in the
  identifier), `index` or `tag`. A `tag` fact holds one platform manifest digest
  per platform, so a moved tag changes nothing until `bazel mod deps
  --lockfile_mode=update --repo_env=RULES_OCX_UPDATE=<names>`. Only a `project`
  (its `ocx.toml` and `ocx.lock`, named so and in one package, in the main
  repository) and an `index` (its snapshot in the main repository) get a target:
  `@<hub>//:update`, an alias of `@ocx_update//:hub_<name>`, which is the fetched
  `ocx` binary itself (`ocx/private/update_repo.bzl`, one symlink rule) with the
  declaration's arguments (`--project <toml> update --no-pull [-g …] [bindings]`
  or `--index <dir> index update <identifier>`, each single-quoted for Bazel's
  `args` tokenizer) and its environment (`RunEnvironmentInfo`) baked in;
  arguments after `--` follow the baked ones. It runs against the user's own
  `OCX_HOME` (`update_env` sets none), with the pinned rows of the env table
  plus `OCX_NO_CONSENT=1`, so no shell-activation consent stamp lands under
  `$OCX_HOME/state/projects/`. A `project` update rewrites `ocx.lock`, renders
  the toolchain home `<project dir>/.ocx/toolchain` beside `ocx.toml` (it holds
  its own `.gitignore`) and writes a render marker under
  `$OCX_HOME/state/projects/<key>/`: `ocx update` has no flag that skips the
  render, and `OCX_TOOLCHAIN_DIR` only relocates it. An `index` update writes
  inside the snapshot directory only (tag roots, the catalog entry and, for a
  published source, a missing `<registry>/config.json`). It runs no Bazel: the extension
  watches the lock and the snapshot, so `MODULE.bazel.lock` follows on the next
  Bazel command. No all-declarations target. A set `RULES_OCX_UPDATE` prints a
  warning on every evaluation. Behaviour per `--lockfile_mode` →
  `.agents/adr/adr_0003_package_locking.md`.
- **`@ocx_tool`**: pinned ocx binary, downloaded per the vendored
  `dist/dist.json` (snapshot of https://setup.ocx.sh/dist.json, releases
  at or above the floor only; empty until an ocx 0.7.0 release is published),
  sha256-enforced. **Floor: ocx ≥ 0.7.0** (`MIN_OCX_VERSION`): rules_ocx reads
  the `manifest.json` (`schema_version` 1) that `ocx vendor` of 0.7.0 writes.
  `ocx.download(version = …)` below the floor fails before any download, and
  the `ocx version` of an `OCX_INSTALL_BINARY` build is checked against it. Each
  host resolves exactly one release triple (Windows: `*-pc-windows-gnullvm`).
  Mirror knobs (site settings, env-only): `OCX_INSTALL_DIST_URL` (manifest),
  `OCX_INSTALL_MIRROR_URL` (artifact host, `<mirror>/<tag>/<filename>`). An
  `OCX_INSTALL_BINARY` + `OCX_INSTALL_BINARY_SHA256` pair replaces the download
  with a local build; a mismatch fails.
- Every ocx run of the extension and the repository rules gets a fresh scratch
  `OCX_HOME` inside its working directory, deleted before return except in
  the extension (`module_ctx` has no `delete`); the client's
  own home is never read. `HOME`, Docker configuration and the rest of the
  process environment are inherited, so credential helpers work. The update
  targets run in the user's own shell and home instead.
- **Policy tier** (`ocx.policy`, root-only, at most one): the build's
  *signature and yank* posture is a function of `MODULE.bazel` alone.
  `allow_unverified` (→ `OCX_NO_VERIFY`) and `allow_yanked` (→ `OCX_ALLOW_YANKED`)
  are **explicit-only** — never read from the ambient environment, always
  written, so an exported CI variable cannot decide what a build verifies or
  accepts. A non-root or duplicate tag `fail()`s before any repo is declared.
  It cannot *enable* verification: a fetch verifies a package only when a
  `[[trust.policy]]` of the config covers it or when the registry's
  `signatures` setting (`if_declared`, the default: the publishers the package
  declares in the index; `required`: refuse a package that declares none; `off`)
  asks for it. The publishers count only from a committed copy of the package
  root, which a fetch's scratch `OCX_HOME` lacks: a digest-pinned request (every
  `project`, `pinned` and `tag` set fetch) verifies nothing by default, and
  `required` refuses it (exit 81); the `tag` fact run and an `index` snapshot
  read the publishers. A `[[trust.policy]]` in the `config` file verifies every
  kind. `allow_unverified` writes `OCX_NO_VERIFY=1` on every call: for every
  registry of the build it turns off the signature check of every package
  (publishers and `[[trust.policy]]`), the refusals that check raises and the
  signed index-catalog check (`index_signature = "enforce"` included). Only a
  `signatures = "required"` that the system config locks for a registry refuses
  it (exit 81, `no_verify_refused`); a locked `[[trust.policy]]` or
  `index_signature` does not, and a document (config layer, patch rule set) has
  no opt-out. `no_config = True` drops the user, home and managed tiers, a
  policy or setting there included, and keeps the sections the system config
  locks and the `config` file, so a build that relies on a policy puts it in
  `config`.

## Invariants — do not violate

1. **Never re-implement OCX internals in Starlark**: no OCI protocol, no
   registry auth, no index/object-store layout knowledge, no lockfile
   parsing. The `ocx` CLI is the only interface. The `manifest.json` that
   `ocx vendor` writes is the one ocx document rules_ocx parses
   (`ocx/private/vendor_manifest.bzl`); the one other ocx report read is the `status` of
   `ocx config update`, to learn whether a managed source was configured. The text
   of `ocx.lock` is stored in a fact and never parsed.
2. `ocx vendor`, `ocx package vendor`, export and import are *experimental* in
   ocx 0.7.x: any 0.7.x release may change them, and the manifest carries no
   compatibility baseline. rules_ocx therefore keeps an exact ocx pin:
   `DEFAULT_OCX_VERSION` (`ocx/private/versions.bzl`) and `dist/dist.json` bump
   **together**, and every ocx bump re-verifies the manifest reader (the
   `update-dist` skill).
3. Extension impls may read `module_ctx.os`, read the tag's `ocx.lock` with
   `module_ctx.read` (its `ocx.toml` only on a miss), walk and read every file
   of an index snapshot, read the `OCX_INSTALL_*` variables and
   `RULES_OCX_UPDATE`, download ocx and run `ocx config update` (the sync of invariant 5, with the
   environment of the run it precedes, unless `no_config`) and
   `ocx vendor --manifest-only`, and only to compute facts that miss. Nothing else: no other getenv, no watch of ambient
   config, never a credential or secret variable. The run inherits the process
   environment (see the env paragraph of the CLI contract). Everything else
   that touches the host stays in repository rules.
4. Every sysexit **reachable from a repository rule** (table in the CLI
   contract section) maps to a fail() naming the user-fixable action, or the
   condition to check, and the exact command where one exists; 75 is retried
   before it ever reaches a fail(). 83 to 87 are retired numbers
   (`ocx_exit::RETIRED`) and 88 is raised only by `--check`, which no rule
   runs: none has an entry.
5. A rule syncs the managed config itself, into its own scratch home: it may
   run `ocx config update` there (one helper, `sync_managed_config` in
   `ocx/private/repo_utils.bzl`) and nothing more. `ocx config setup`, `ocx self
   setup`, and `ocx shell allow` / `ocx shell revoke` (which write and delete
   the per-project consent stamp under `$OCX_HOME/state/projects/`) stay
   forbidden. The client's own home is never read or written. `ocx vendor`
   writes no consent stamp.

## ocx CLI contract

- The only ocx argv rules_ocx builds is `ocx --format json vendor …` and
  `ocx --format json package vendor …` (the extension adds `--manifest-only`,
  which writes the manifest and no files, and `--remote` for a `tag`
  declaration), plus `ocx --format json config update`
  (the sync of a managed config into the scratch home, built only by
  `sync_managed_config`; `scripts/check_ocx_interface.py` admits it in
  `repo_utils.bzl` and its test and still refuses `config setup` everywhere),
  plus, only as the baked arguments of
  the update targets (`bazel run @<name>//:update`), the two forms of the
  `update` command: `ocx --project <toml> update --no-pull …` and
  `ocx --index <dir> index update <identifier>`
  (`scripts/check_ocx_interface.py` admits them only in `update_repo.bzl` and its test, fails
  on any other argv, and on any ocx-home path segment). Root flags precede the
  subcommand: `--format json --frozen --project <toml> --index … --blob-dir …`
  (`--frozen` only for kind `index`). The one other call is `ocx version`, which
  the local-binary check (`ocx/private/download.bzl`) runs on the
  `OCX_INSTALL_BINARY` build.
- `manifest.json` (`schema_version` 1: the `ocx inspect` report for the
  selection plus a `vendor` object, which `--manifest-only` omits) is read by
  `ocx/private/vendor_manifest.bzl`. The keys it reads: `platform`;
  `packages[].{identifier, pinned_identifier, digest}`;
  `packages[].resolution.chain[].{digest, role}` (the `image_index` role gives
  the index digest); `packages[].closure.surface.interface.{binaries[].name,
  entrypoints[].name}`; and
  `vendor.{link_modes.{symlink, hardlink}, packages[].{identifier,
  pinned_identifier, digest, package_dir, content_dir, entrypoints_dir?,
  symlinks[].{path, link_target}, hardlinks[].files}, launchers[].{name,
  launcher_path, record_path}}`. It treats the manifest as untrusted. Every path
  field is a non-empty relative path of label-safe ASCII with no empty, `.` or
  `..` segment (on Windows also no device name and no trailing dot or space),
  and the checks differ by field: `content_dir` and `entrypoints_dir` lie under
  their `package_dir`; a symlink `path` and every hard-linked file lie under
  their package's `content_dir`; `package_dir`, `launcher_path` and
  `record_path` have no directory to lie under, but `record_path` is in the same
  directory as its `launcher_path`. A link target is relative, is resolved
  lexically and through the other declared links (at most 40 expansions), and
  may not climb out of `content_dir`. Exact duplicate symlink paths, a symlink
  that is also a hard-linked file and a symlink below another symlink are
  refused (paths that differ only by case are legitimate package content, e.g.
  terminfo); a hard-link group needs at least two paths. Launcher names are one
  safe segment and unique, and so are tag names. A manifest whose platform
  differs from the requested one, or a Windows set that lists links, fails.
- Sysexits: ocx names the caller's next action with the code and the cause
  with the `error.detail` slug. `SYSEXIT_HINTS` (`ocx/private/repo_utils.bzl`)
  maps each code a repository rule can reach to a `fail()` naming the
  user-fixable action:
  - 64 usage: an identifier or platform that does not parse, a group or
    binding ocx.toml does not hold, a Sigstore `rekor_url` ocx refuses
    (`invalid_endpoint_url`), a flag ocx names as removed (`removed_spelling`:
    an ocx newer than this rules_ocx knows, so move the ocx pin or rules_ocx).
  - 65 data: `lock_stale`, a yanked release, a digest mismatch, a layer or
    link ocx refuses to vendor, a signature or certificate chain that does not
    verify (`signature_invalid`, `cert_chain_invalid`: report it to the
    publisher or do not use the package, never `allow_unverified`), an extra
    CA file with no certificate.
  - 69 unavailable: a TLS certificate refusal, a registry or index error that
    is not transient, a transparency log that refuses to serve its public key
    (a refused certificate or a 4xx answer).
  - 74 io: a local read or write, or a file the configuration names.
  - 75 transient: a host that does not resolve, a dropped connection, 408 / 429
    / 502 / 503 / 504, an incomplete download, a transparency log that does
    not answer. The only retryable code
    (`error.retryable` is true for kind `temp_fail` alone); retried twice.
  - 77 permission: an OS refusal; a certificate identity, issuer or index
    publisher mismatch (`identity_mismatch`, `issuer_mismatch`,
    `publisher_mismatch`: correct the identity or issuer the policy expects, or
    do not use the package). A registry 403 and a proxy 407 are 80.
  - 78 config: `lock_missing`, `no_host_platform_manifest`, an unsynced
    required managed config, a trust root or policy ocx cannot load, a private
    registry address, an invalid or retired `OCX_*` / `RUST_LOG` / `OCX_LOG_*`
    value (`invalid_env`, `retired_env`: ocx names the variable and exits
    before any command), a registry user variable without its token.
  - 79 not found: a missing reference, a tag with no build for the platform, a
    named file, no signatures found (also a registry without the OCI Referrers
    API: verification reads it as unsigned).
  - 80 auth: a registry 401 / 403, a proxy 407, a credential helper failure.
  - 81 blocked by policy: offline, frozen, an expired index catalog,
    `publishers_required`, `document_signature_required` (a config document or
    patch rule set without a signature a policy allows: sign it or add a
    policy; `allow_unverified` does not apply to a document), `no_verify_refused`
    (`allow_unverified` against a system config that requires signatures).
  - 82 unsupported, retrying never helps: `unsupported_key_backend`,
    `config_requires_newer_ocx`, `publishers_unrecognized`,
    `index_publishers_unrecognized`, `patch_rule_unsupported`.
    `referrers_unsupported` is absent: only the write path raises it.
  - `ocx.policy(allow_unverified = True)` is offered only in the clause that
    names the cause it answers, after that cause's fix: a transparency log that
    refuses to serve its key (69) and a package with no signature (79). An OS refusal or a
    signer mismatch (77), a missing reference, tag or platform (79) and the
    other causes of 69 carry none: a safer action exists, or it would not help.
    It skips verification for every package of the build, and a system config
    that requires signatures refuses it (81). A signature that does not verify
    (65) and a document (81) never get it.
- Config precedence, lowest first: the system file (`/etc/ocx/config.toml` on
  Linux and macOS; `%ProgramFiles%\ocx\config.toml` on Windows, `C:\Program
  Files` when `ProgramFiles` is unset, empty or POSIX-absolute; a symlink
  there is exit 78) → the user config dir (`<dir>/ocx/config.toml`) →
  `$OCX_HOME/config.toml` → the managed-config snapshot → the `OCX_CONFIG`
  path list → `--config` (rules_ocx passes none). The scratch `OCX_HOME` holds
  neither of its two files, so those tiers are empty in a fetch run; the tag's
  `config` label sets `OCX_CONFIG`. `no_config` (`OCX_NO_CONFIG=1`) drops the
  user, home and managed tiers, loads the system file and keeps only the
  sections it locks (`[registry]`, `[registries]`, `[mirrors]`, `[patches]`,
  `[[trust.policy]]`, `[sigstore."<host>"]`, `[records]`, `[telemetry]`,
  `[facts]`, a locked extra CA pair). An explicit `OCX_CONFIG` entry
  loads under `no_config` too, so rules_ocx blanks the ambient value and sets the
  `config` attr instead. The repository rules watch the system file and, unless
  `no_config`, the user file (`ambient_config_paths()`); the update targets are
  not watched.
- Env handling is one classified table, `OCX_ENV_CLASSES`
  (`ocx/private/repo_utils.bzl`), 19 rows in four classes:
  - *site* (11, forwarded verbatim by repository rules): `OCX_MIRRORS`,
    `OCX_INSECURE_REGISTRIES`, `OCX_OFFLINE`, `OCX_FROZEN`, `OCX_REMOTE`,
    `OCX_JOBS`, `OCX_INDEX`, `OCX_DEFAULT_REGISTRY`, `OCX_MANAGED_CONFIG`,
    `OCX_EXTRA_CA_CERTS`, `OCX_VENDOR_PATCHES`.
  - *translucent* (2, ambient unless a tag attr overrides): `OCX_CONFIG` (attr
    `config`; an ambient value is a path list, `:` on Unix and `;` on Windows,
    split without quote handling, each entry absolute and watched; the attr's
    path is refused when it holds the separator, which ocx would read as two
    files) and `OCX_NO_CONFIG` (attr `no_config`).
  - *explicit* (2, never read from the environment, always written from the
    resolved `ocx.policy()`): `OCX_NO_VERIFY`, `OCX_ALLOW_YANKED`.
  - *pinned* (4, a fixed value on every call): `OCX_PROJECT` (empty),
    `OCX_QUIET` `0`, `OCX_NO_PROJECT` `1`, `OCX_NO_CONFIG_REFRESH` `1`. The
    update targets add `OCX_NO_CONSENT` `1`.

  The getenv-declared passthrough is site ∪ translucent: 13 variables.
  `OCX_HOME` is resolved to a scratch directory, never forwarded. The extension
  reads no variable of the table (invariant 3): its `ocx config update` sync and its
  `ocx vendor --manifest-only` run take the pinned and explicit rows and the tag's attrs, and inherits the
  rest of the process environment through `module_ctx.execute`. That is the
  design: routing configuration (mirrors, registries, index) and credentials
  must reach it, and any difference
  they cause in the tool list is caught by the set repository's cross-check.
  `OCX_MIRRORS`, `OCX_INSECURE_REGISTRIES` and `OCX_EXTRA_CA_CERTS` can weaken
  transport; so can the variables the table does not list, which ocx inherits
  from the Bazel process: the proxy variables (`HTTPS_PROXY`, `HTTP_PROXY`,
  `ALL_PROXY`, `NO_PROXY`, lower-case spellings too) change routing, and on
  Linux `SSL_CERT_FILE` / `SSL_CERT_DIR` change the host trust store. Bazel does
  not know them, so a change does not refetch. Digest-pinned references and a
  locked system config are the mitigation.
- **Sigstore trusted root.** The verification attached to `vendor` (and
  `install`, `pull`) takes its root from a `[sigstore."<host>"]` table of the
  config tiers, then the convention file `$OCX_HOME/sigstore/trusted-root.json`
  (never present: the scratch home), the trust-root cache, TUF. The one
  environment variable naming a root, `OCX_SIGSTORE_TRUSTED_ROOT`, is
  read by `ocx package verify` and `ocx package sbom` alone, which no rule runs,
  so rules_ocx has no attr or row for it. A build pins a root in the `config`
  file (`trusted_root_json`, or a `trusted_root` path that resolves against that
  file's directory: `config` reaches ocx by path, not as a copy, and only the
  config file is watched). Any file a watched config file points at is
  unwatched whichever tier names it: a `trusted_root`, the path form of
  `extra_ca_certs` and the `key` file of a `[[trust.policy]]` signer; the inline
  forms `trusted_root_json`, `extra_ca_certs_pem` and `key_pem` keep the content
  in the watched file. An ambient `OCX_CONFIG` or user config can supply a
  table too; `no_config = True` with a `config` that carries it closes that.
  A table the system config locks wins over `config`.

## Workflow

- `task verify` — lint + workflow lint + basic-tier tests + examples + site build. Run after any change.
  CI (`verify-basic` per PR, `verify-deep` nightly) runs the `ci:*` tasks of `taskfile.yml`; deep covers
  the Bazel 9.x test run (plus a rolling run that never blocks), examples, BCR parity, the Windows
  runfiles and update-target rows and offline determinism.
- `bazel test //...` — unit tests (no network) + docs freshness.
- Examples under `examples/*` are the integration tests (live ocx.sh
  registry — dogfooding); each is its own module with `local_path_override`.
  No example or e2e module sets `config` or `no_config` — that tier has unit
  coverage only. `examples/package` does declare `ocx.policy()` at its
  defaults, so the tag's acceptance is covered end to end; its weakening effects are not.
- `task site:lighthouse` — Lighthouse 100x4 + budgets (`site/lighthouse.budgets.mjs`) over every built
  site page, mobile; `task site:test` is its offline unit test. CI runs both on site PRs.
- `bazel run //docs:update` regenerates stardoc output; CI diff_tests it.
- `task dist:update` refreshes `dist/dist.json`.
- Conventional Commits; changelog via git-cliff; never push to remote;
  never commit to `main`.

## Dogfooding

The dev toolchain comes from the committed `ocx.toml`/`ocx.lock` (task in the default group; groups
`lint`, `test`, `build`, `release` and `docs` by CI role, e.g. `ocx exec -g lint -- <tool>`: buildifier,
actionlint, shellcheck, hawkeye, lychee, prek, gitleaks, grim and uv in `lint`; bazelisk in `test` and
`build`; git-cliff in `release`; node and pnpm in `docs`). The lint group is also what `@dev_tools`
exposes to Bazel.
ocx's prompt hook activates it: `ocx self setup --hook` once, then
`ocx shell allow` in this checkout (the hook stays inert until the project
has a consent stamp); `ocx exec [-g <group>] -- <cmd>` for a one-off. buildifier comes from ocx
(`task buildifier:check` / `buildifier:fix`); there is no `buildifier_prebuilt` dev dependency.

## Spec / plan / ADR conventions

- Specs live in `.agents/specs/`, plans in `.agents/plans/`, ADRs in
  `.agents/adr/`, research notes in `.agents/research/`; format: plain
  markdown per the templates in `.agents/templates/`.
- `.agents/worktrees/` holds transient agent checkouts (gitignored);
  `.agents/memory/` is team-shared and committed.

## Product

- What: Bazel module extension provisioning dev tools via the OCX package
  manager (OCI-backed, content-addressed).
- Users: Bazel monorepo maintainers; runs local + CI.
- Related repos: ocx-sh/ocx (CLI), ocx-sh/setup.ocx.sh (installer).
- Research keywords: Bazel module extensions, repository rules, hermetic
  dev tools, OCI artifacts as packages, tool provisioning.
- Comparable tools: theoremlp/rules_multitool, rules_nixpkgs,
  buildifier_prebuilt (single-tool); outside Bazel: aqua, mise, Hermit.

## Agent notes

- **This file is the single source of truth for agent context. Edit only
  AGENTS.md** — `CLAUDE.md` is a one-line `@AGENTS.md` import shim and must
  stay that way.
- The repo-owned rules (Starlark style, release, dist snapshot, mirror auth)
  and the `update-dist` skill live in `agent-config/`, declared in
  `grimoire.toml`; the bundles there add the rest. `grim install` (`task
  setup`) renders them into `.claude/rules/` and `.claude/skills/` for Claude
  Code, `.opencode/rules/` and `.opencode/skills/` for opencode (`opencode.json`
  loads the rules) and `.agents/skills/` for codex. The rendered files are
  committed and marked generated: change `agent-config/` or `grimoire.toml`,
  run `task setup`, commit the output; `task grim:check` fails on drift. Claude
  Code and opencode load the rules; other harnesses read them before touching
  those areas.
- Use non-interactive shell flags (`cp -f`, `rm -f`, `apt-get -y`, …) —
  interactive prompts hang agents.
