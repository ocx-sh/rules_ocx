# ADR: Package locking through module lock facts, and the update targets

## Metadata

**Status:** Accepted
**Date:** 2026-12-15
**Deciders:** owner
**Issue/Ticket:** https://github.com/ocx-sh/rules_ocx/issues/37
**Related PRD:** N/A
**Architectural Conventions:**
- [x] Decision follows this project's stated architectural conventions /
      golden path
- [ ] OR the deviation is justified in the Rationale section below
**Domain Tags:** integration, infrastructure, persisted format
**Supersedes:** N/A
**Superseded By:** N/A

**Classification:** one-way door, medium. The fact JSON is persisted in users' `MODULE.bazel.lock`, and the `update` target names and `RULES_OCX_UPDATE` are user-facing.

## Context

rules_ocx needs the tool names of a declaration before it fetches any set repository, so that the hub can declare its targets.
A fact in `MODULE.bazel.lock` carries them.
A fact must also make a build independent of a moving tag: a tag that moves changes nothing until someone updates on purpose.

Four kinds of declaration exist, and each has one lock:

| Kind | Declaration | Its lock | What moves it |
|---|---|---|---|
| `project` | `ocx.project` | `ocx.lock` | `ocx update` (the `update` target) |
| `index` | `ocx.package` with `index` | the committed index snapshot | `ocx index update` (the `update` target) |
| `tag` | `ocx.package`, no digest, no `index` | one platform manifest digest per platform, in the fact | `RULES_OCX_UPDATE` |
| `pinned` | `ocx.package` whose identifier ends in `@sha256:<digest>` | the identifier | an edit of the identifier |

Bounds that bind this record:

- A lock holds platform manifest digests only, never an image index digest. A registry may drop an image index once no tag points to it, so a declared index digest is only the input of a resolve.
- `manifest.json` is the only ocx document rules_ocx parses (ADR 0002). It derives no file name and re-implements no ocx behaviour.
- `ocx vendor` and `ocx package vendor` are experimental in ocx 0.7.x. The manifest carries no compatibility baseline, so rules_ocx keeps an exact ocx pin and re-checks its manifest reader on every ocx bump.
- Bazel 9 is the floor (`bazel_compatibility = [">=9.0.0"]`), and facts need it.

### What Bazel guarantees

- A fact is persisted in `MODULE.bazel.lock` and is replaced by what the run returns.
- A fact hit makes no request and runs no ocx. The extension is `reproducible = True`, so it runs once per changed input or new output base.
- No flag re-resolves a fact. A value read with `module_ctx.getenv` is a recorded input, so a changed `--repo_env` runs the extension again with the stored facts still passed in. That is what `RULES_OCX_UPDATE` uses.
- Under `--lockfile_mode=error` a fact miss still runs the extension, and then Bazel fails with its "has changed its facts" text.
- A consumer repository can register Bazel's lockfile merge driver with the line `MODULE.bazel.lock merge=bazel-lockfile-merge` in its own `.gitattributes`, which merges `facts` per key. That is advice to a consumer repository: rules_ocx ships no such line, and this repository's own `.gitattributes` merges its lockfile with `merge=union`.

## Decision Drivers

- A moved tag changes nothing until someone updates on purpose.
- One lock per declaration, and an update moves that lock and nothing else.
- A fact hit runs no `ocx` and makes no request.
- rules_ocx owns no Bazel file format and no ocx file format.
- A plain `bazel build` under `--lockfile_mode=error` stays the CI gate.

## Considered Options

### Update mechanism

**U1: the target is the fetched `ocx` binary with the arguments and environment of its declaration baked in.** `bazel run @<hub>//:update` is one `ocx` invocation. `ocx` writes `ocx.lock` or the snapshot itself, and the extension watches both, so `MODULE.bazel.lock` follows on the next Bazel command.

**U2: the target edits `MODULE.bazel.lock`.** It runs `ocx`, computes digests and rewrites the facts entry. It parses and rewrites a Bazel-owned file (a JSON string inside JSON) and races a running server that also writes it.

**U3: a program that runs `ocx` and then `bazel mod deps` itself.** It leaves both locks consistent in one step, but needs a generated program per host (a shell script and a batch file), a plan file, value checks for every tag value that reaches generated program text, and a nested Bazel call.

### Fact key

**K1:** `package|<hub name>` (one fact per declaration, no tier in the key). **K2:** `<tier>|<hub name>`. **K3:** one fact per platform. **K4:** `package|<identifier>`, shared by declarations.

K3 lets a shallow merge combine platforms from two different resolves, which breaks "a package updates all its listed platforms together". K4 shares one fact between declarations with different `platforms` and between modules. K1 and K2 differ only by the tier prefix; K2 keeps a project and a package of one name apart.

## Decision Outcome

**Chosen:** U1, and K2. The facts carry `"v": 1`. Every kind except `project` stores per-platform manifest digests, and its sets vendor `<repo>@<digest>`.

**Rationale:**

- U1 leaves `ocx.lock`, the snapshot and `MODULE.bazel.lock` consistent without rules_ocx writing a Bazel file, and the target is one `ocx` command with no program of its own.
- A tag or digest declaration whose sets vendor a platform manifest digest is a function of that digest. A registry that collects the image index does not break a locked checkout.
- K2 is one value per declaration, so a per-key merge keeps one side's whole resolve, and `git diff` shows the old and new digests under one key.

### Consequences

**Positive:**

- Every kind is locked and the extension is `reproducible = True`. A `tag` or `pinned` set vendors a digest and is reproducible too; a `project` set is a function of `ocx.lock`.
- A fact hit runs no `ocx` and makes no request, offline or not.

**Negative:**

- A tool named `update` cannot be exposed by a hub, because the hub's `update` target takes the name. The collision fails with the existing text of `hub_content_error`.
- A fresh offline checkout of a `tag` declaration without a committed fact cannot build, because the lock does not exist yet.
- An update of a `tag` declaration is a Bazel command with an environment switch, not a `bazel run` target.
- A cold output base still downloads `ocx` and runs one vendor per set it fetches. A reproducible set can come from a remote repository contents cache (`e2e/rbe/tests/test_caches_facts.py`).

**Risks:**

- The facts documentation speaks of "universally true facts". A fact for a moving tag stretches that wording, although each recorded digest is immutable. The set checks its vendored root digest against the fact.
- An old platform manifest survives a tag move only while the registry keeps it. `ocx package push` writes keep tags (`__ocx.keep.<algorithm>-<hex>`), which is an ocx convention, not an OCI guarantee. When a manifest is gone the set fetch fails and its hint names the update.
- A signature or attestation attached to the image index only is checked when the tag is resolved (a miss or an update), not when a set vendors the pinned manifest.
- A fact edited by hand to name another platform's manifest for P vendors that manifest. The fact is committed text and shows in `git diff`; a pin is trusted like an `ocx.lock` pin, and the set's root-digest check only compares the vendored root with the fact. A pin can name only a digest of the declared repository, because the set builds its identifier from the declared one.
- An `index` fact covers every file under the snapshot directory. For a published registry ocx derives a catalog (`<registry>/c/index.json`) from the committed roots, and writes it on `ocx index update` and on any resolve against the snapshot. The fact records the snapshot after the last resolve of the evaluation, so a checkout without the catalog costs one ocx run per declaration and then matches the lock; the committed snapshot holds the catalog as ocx leaves it. Declarations that share a snapshot directory record the same state. `e2e/rbe/tests/test_package_lock.py` tests this.

**Reversibility:** medium. The fact schema moves again with a `v` bump, at the cost of one miss per declaration.

## Non-Functional Requirements

| Axis | Impact of this decision |
|---|---|
| Scalability | A `tag` or `pinned` fact is about 400 bytes plus about 150 per platform (estimate, not measured); an `index` fact adds about 100 bytes per snapshot file; a `project` fact holds the full `ocx.lock` text. |
| Availability | A fact hit needs no registry. A moved or deleted tag does not affect a locked checkout until the old platform manifest is gone from the registry. |
| Latency | A hit runs no ocx. A miss runs one `ocx vendor --manifest-only` per listed platform. |
| Security | Every `ocx` call of the extension and the set repositories uses a scratch `OCX_HOME`. A pin can name only another digest of the declared repository. The `update` targets run the user's own `ocx` with the user's own rights, in the user's own `OCX_HOME`. |
| Cost | An update of a tag costs one `ocx vendor --manifest-only` per platform. |
| Operability | Result lines per declaration and platform, a stable fact key for a one-entry `git diff`, and a failure hint that names the fix. |

## Technical Details

### Declaration kinds

`declaration_kind` (`ocx/private/facts.bzl`) classifies each tag once, before any fact lookup, in this order:

1. `ocx.project` is kind `project`.
2. `ocx.package` whose identifier ends in `@sha256:<64 lowercase hex>` is kind `pinned`. An `index` on it still routes ocx, but it is not the lock.
3. `ocx.package` with `index` is kind `index`.
4. Any other `ocx.package` is kind `tag`.

An identifier whose first character is not `A-Za-z0-9` fails before any `ocx` run, so a value starting with `-` never reaches ocx's argv as a flag.

### Fact key and value

- Key: `project|<name>` or `package|<name>`, where `<name>` is the hub name. Bazel refuses two repositories of one name.
- Value: a JSON object stored as `json.encode` text, with `"v": 1`. A value that is not valid JSON, is not an object, carries another `v` or kind, lacks a field, has a mistyped field, has a tool row that is not a `[name, kind]` string pair, holds a `pins` value that is not `sha256:<64 lowercase hex>`, lacks a pin for a listed platform (kinds other than `project`) or holds a snapshot path that breaks the path rules is a silent miss: the declaration resolves again and the stored text is replaced.
- Every input below is compared exactly with the tag. A difference is a miss. `platforms` and `identifier` are inputs, so editing either resolves the whole declaration again, every platform.
- `tools` is `{platform: [[name, kind], ...]}` with one key per entry of `platforms`. `kind` is `binary` or `entrypoint`, from `closure.surface.interface` of the root.
- `schema_version` is the manifest's, 1.
- `pins` maps each listed platform to the bare digest of its root platform manifest, `packages[].digest` of the one package of the resolve. No image index digest is stored. The set builds the identifier it vendors from the declared one: the tag and any digest are removed and `@<pin>` is added.
- The inputs are `bindings`, `groups`, `identifier`, `kind`, `lock`, `name` and `platforms` for every kind, with the fields a kind does not use empty. `kind` `index` adds `snapshot`. `config`, `no_config`, `blob_dirs`, the policy and the ocx version are not inputs on purpose: a digest is a content address, and a mirror or another ocx does not change it. A user who changed a mirror and wants the tag read again runs the update.
- `identifier` is an input in every kind: a copy of the `MODULE.bazel` text compared to detect an edit. It is never a lock value, so a declared image index digest in it does not make the fact lock an index.
- `lock` (kind `project`) is the full `ocx.lock` text. The toml is read on a miss only: a toml edit without `ocx lock` keeps the fact a hit and fails at the set fetch with ocx's exit 65.
- Signatures are verified at every set fetch, so a fact computed under `allow_unverified` decides only tool names.

A `tag` fact:

```json
{
  "bindings": [],
  "groups": [],
  "identifier": "ghcr.io/acme/jq:1.8",
  "kind": "tag",
  "lock": "",
  "name": "jq",
  "pins": {
    "linux/amd64+libc.glibc": "sha256:1111111111111111111111111111111111111111111111111111111111111111",
    "linux/arm64+libc.glibc": "sha256:2222222222222222222222222222222222222222222222222222222222222222"
  },
  "platforms": ["linux/amd64+libc.glibc", "linux/arm64+libc.glibc"],
  "schema_version": 1,
  "tools": {
    "linux/amd64+libc.glibc": [["jq", "binary"]],
    "linux/arm64+libc.glibc": [["jq", "binary"]]
  },
  "v": 1
}
```

A `pinned` fact has the same shape. The declared digest may name an image index or a platform manifest; either way `pins` holds the platform manifest digest each platform resolved to.

A `project` fact has `pins` `{}`: the lock is the authority and a project set has many roots. Its `lock` holds the `ocx.lock` text, `groups` and `bindings` hold the tag's.

An `index` fact has `pins` as above and adds `snapshot`:

```json
"snapshot": {
  "files": [
    ["registry.example/config.json", 87, 1204118871],
    ["registry.example/p/rig/tool.json", 412, -1288001112]
  ]
}
```

- `files` lists `[path, length, hash]` for every file under the `--index` directory, sorted by path. `length` is the length of the file text in characters. `hash` is Starlark `hash()` of the text, the same algorithm as Java's `String.hashCode()` (https://bazel.build/rules/lib/globals/all#hash).
- Every path is relative, `/`-separated, with no `..`, no empty segment, no `\` and no drive letter. A snapshot holding another path fails the extension; a stored fact holding one is a miss.
- The extension walks the directory with `readdir(watch = "yes")` and reads each file with `module_ctx.read(..., watch = "yes")`, so an edit, an added file or a removed file runs the extension again, and a missing directory reads as empty and misses. The watched walk happens once per snapshot directory in an evaluation, and every declaration of that directory takes its hit decision from it. After the last resolve, the extension walks each directory a miss resolved against once more, with `watch = "no"`, and every missed declaration of that directory records that walk: ocx completes the snapshot's derived catalog during a resolve, and Bazel fails an evaluation that watches a path whose state changed after its first read.
- rules_ocx does not know the index layout: it identifies the snapshot by file length and hash.
- `hash()` is 32 bits. A collision can only leave a stale fact. It cannot change what is built, because an `index` set vendors the tag through the snapshot and checks its root digest against the fact.

### Behaviour per `--lockfile_mode`

| Mode | Fact hit | Fact miss | `RULES_OCX_UPDATE` names a `tag` declaration |
|---|---|---|---|
| `update` (default) | used; no ocx, no request | resolves, writes the fact | resolves again, writes the new fact |
| `refresh` | used | resolves, writes | as `update` |
| `error` | used | runs ocx, then Bazel fails with its "has changed its facts" text | unchanged digests pass; moved digests fail with that text |
| `off` | no facts read | resolves every declaration; nothing written | as a miss |

A moved tag does not fail `error` mode: the fact still answers.

### Extension algorithm

For each declaration, after the name, platform and duplicate checks:

1. Classify the kind (§ Declaration kinds).
2. For kind `index`, walk the snapshot, watched, once per directory in the evaluation (a later declaration of the same directory reuses the walk), and compute `[path, length, hash]` rows. For kind `project`, read `ocx.lock`.
3. Look up `<tier>|<name>`. It is a hit when the value decodes, `v` is 1 and every input equals the tag's (for kind `index`, `snapshot.files` too).
4. A hit is ignored when the kind is `tag` and `RULES_OCX_UPDATE` names this hub. The variable is read once with `module_ctx.getenv` and split on `,`; a repository name cannot hold a comma.
5. On a hit, use the stored value.
6. On a miss, fetch the ocx binary once and run, for each listed platform, `ocx --format json [--remote] [--frozen] [--project P] [--index I] [--blob-dir D]... [package] vendor -o OUT -p PLATFORM [-g G]... [IDENT|NAMES] --manifest-only`, each in its own scratch `OCX_HOME` and output directory:
   - `--remote` for kind `tag` only. The resolve reads the live tag, and a tag does not resolve on a fresh `OCX_HOME` without it.
   - `--frozen` for kind `index` only, so a snapshot that lacks the tag fails instead of falling back to the registry.
   - Kinds `pinned` and `project` get neither flag.
   - The link flags are absent: ocx refuses them beside `--manifest-only`.
7. Parse each manifest. Record `tools` per platform. For kind `index`, the fact holds the snapshot as it is after the last resolve of the evaluation (step 10). For kinds other than `project`, record `pins[platform]` as the root digest; a manifest without exactly one root fails with `rules_ocx: '<name>': ocx package vendor reported <n> roots; a package needs exactly one`.
8. For kind `tag`, compare the image index digest of every platform's root (`resolution.chain` entry with role `image_index`). When two platforms report different index digests the tag moved during the resolve: resolve the whole declaration once more, and a second mismatch fails with `rules_ocx: the tag of '<name>' moved while it was resolved; run the update again`. A root with no image index (the identifier named a platform manifest) skips the check. The index digest is never stored.
9. Declare one set repository per platform, the hub, and the `ocx_update` repository entry for a declaration with a target.
10. After the last declaration, walk each snapshot directory that a miss resolved against once more, with `watch = "no"`, and record that walk in the fact of every missed `index` declaration of the directory. Then print the result lines (§ Output lines).

A declared platform without a build is not checked by rules_ocx. The `--manifest-only` run for it exits 79 for a package (the tag has no build for the platform) or 78 for a project (`ocx.lock` has none), and the failure text shows ocx's message, which names the platform.

The extension returns `extension_metadata(reproducible = True, facts = …)` with every declaration's fact. A failed evaluation returns no facts.

The extension's `ocx` environment is the pinned rows of `OCX_ENV_CLASSES`, the policy pair, the tag's `config` and `no_config`, and a scratch `OCX_HOME`. `module_ctx.execute` inherits the rest of the process environment, so an ambient `OCX_OFFLINE`, a mirror variable and `HOME` (Docker credentials, the user config) reach the resolve. The extension reads none of them with `getenv`, which would make each a recorded input of every evaluation.

When `RULES_OCX_UPDATE` names anything, every evaluation prints a warning, so a variable left exported in a shell does not go unnoticed.

### Set repository per kind

| Kind | `package` passed to ocx | Extra root flags | `expected_digest` |
|---|---|---|---|
| `tag`, `pinned` | `<declared registry/repo>@<pins[platform]>` | `--index` if given (routing) | `pins[platform]` |
| `index` | the identifier as declared | `--frozen --index SNAPSHOT` | `pins[platform]` |
| `project` | none (`--project`) | `--project TOML` | none |

A `tag` or `pinned` set vendors `repo@<platform manifest digest>` with `-p PLATFORM` and needs no `--remote`. Its identifier is digest-pinned, so the set repository is reproducible. An `index` set vendors the declared identifier through the snapshot and is not.

The set repository checks the vendored manifest against the fact (`cross_check`):

- The manifest's platform equals the requested platform.
- Sorted `name:kind` of the manifest's tools equals the fact's rows.
- The manifest's roots are exactly the recorded digest (skipped when `expected_digest` is empty).

A mismatch fails with `rules_ocx: the vendored set for <platform> disagrees with the fact in MODULE.bazel.lock: <clauses>; <tail>`. The tail names the fix for the kind:

| Kind | Tail |
|---|---|
| `tag` | `run bazel mod deps --lockfile_mode=update --repo_env=RULES_OCX_UPDATE=<name>` |
| `index` | `the snapshot changed outside the update: run bazel run @<name>//:update or restore the snapshot` |
| `pinned`, `project` | `run bazel mod deps --lockfile_mode=update` |

### The `update` targets

`@<hub>//:update` is an alias of `@ocx_update//:hub_<name>`. The `ocx_update` repository (`ocx/private/update_repo.bzl`) holds one executable target per updatable declaration. The target is a symlink to the fetched `ocx` binary (`ocx.exe` on Windows) with arguments and environment baked in, so `bazel run` starts that binary and nothing else.

- A declaration has a target only when `ocx` may write its lock:
  - kind `project`, whose `ocx_toml` and `ocx_lock` are main-repository files named `ocx.toml` and `ocx.lock` in one package;
  - kind `index`, whose snapshot is a main-repository file.
  
  The label's repository decides, not the module that declared it. Kinds `tag` and `pinned`, and a declaration whose file belongs to a dependency, have no target and no hub alias; the dependency's own module updates its files.
- Baked arguments, each single-quoted for Bazel's `args` tokenizer:
  - `project`: `--project <ocx.toml> update --no-pull [-g <group>]... [<binding>]...`;
  - `index`: `--index <snapshot> index update <identifier>`.

  A group, binding or identifier starting with `-` fails the repository. Arguments after `--` follow the baked ones; they do not replace them.
- Baked environment (`RunEnvironmentInfo`): the pinned rows of `OCX_ENV_CLASSES`, `OCX_NO_CONSENT=1`, then for `no_config` the hermetic rows blanked and `OCX_NO_CONFIG=1`, then `OCX_CONFIG` set to the declared `config`, then `OCX_NO_VERIFY` and `OCX_ALLOW_YANKED` from `ocx.policy()`, always written. It sets no `OCX_HOME`: the target runs in the invoker's `OCX_HOME`, unlike the fetch runs.
- What each target writes:
  - `ocx update --no-pull` rewrites `ocx.lock` (one atomic rename by `ocx`), renders `<project dir>/.ocx/toolchain` (it ignores itself in git), and writes a render marker under `$OCX_HOME/state/projects/<key>/`. With `OCX_NO_CONSENT=1` it writes no consent stamp.
  - `ocx index update` changes only the snapshot directory (it writes `<registry>/config.json` and the catalog `<registry>/c/index.json` there, and the snapshot is committed whole).
  - Neither runs Bazel. The extension watches `ocx.lock` and the snapshot, so `MODULE.bazel.lock` follows on the next Bazel command, which records the new fact without `RULES_OCX_UPDATE`.
- There is no all-declarations target. A `tag` moves with `bazel mod deps --lockfile_mode=update --repo_env=RULES_OCX_UPDATE=<name>[,<name>...]`; the extension then resolves the named `tag` declarations again and leaves other facts alone. A name that is a `project`, `index` or `pinned` hub is ignored.
- `ocx_update` is not reproducible: its arguments hold absolute paths of this machine.
- The target fetches `ocx` only when it is built; a plain build that only fetches the hub does not.

### Output lines

The extension prints these lines as Bazel `DEBUG:` lines on stderr. The text after `rules_ocx: ` is the contract.

| Line | When |
|---|---|
| `rules_ocx: <name> <platform>: sha256:<old> -> sha256:<new>` | kinds `tag`, `pinned`, `index`, when a stored fact is replaced and that platform's pin differs |
| `rules_ocx: <name>: unchanged` | a declaration named in `RULES_OCX_UPDATE` whose fact did not change |
| `rules_ocx: <name>: tools recomputed from the new ocx.lock` | kind `project`, when its fact is replaced |
| `rules_ocx: RULES_OCX_UPDATE=<names> is set; those tag declarations resolve again on every evaluation while it is set` | every evaluation with the variable set |

`ocx update` and `ocx index update` print their own reports. `git diff MODULE.bazel.lock` shows the move under one key per declaration.

### Failure hints

A failed `ocx` run fails with the run, its exit code and stderr, then the hint of that exit code from `SYSEXIT_HINTS` (`ocx/private/repo_utils.bzl`; codes 64, 65, 69, 74, 75, 77, 78, 79, 80, 81 and 82; 75 is retried twice before it fails). The kinds add a second `hint:` line:

| Failure | Exit codes | Hint |
|---|---|---|
| resolve of a `tag` declaration | 69, 75, 81 | `MODULE.bazel.lock holds no digests for '<name>'; resolve the tag once online and commit MODULE.bazel.lock, pin a digest in the identifier, or give the package an index snapshot` |
| resolve of an `index` declaration | 81 | `the index snapshot <label> has no entry for <identifier>; run bazel run @<name>//:update` |
| set fetch of a `tag` declaration | 69, 75, 79 | `the platform manifest MODULE.bazel.lock pins for '<name>' may be gone from the registry; run bazel mod deps --lockfile_mode=update --repo_env=RULES_OCX_UPDATE=<name>` |
| set fetch of a `pinned` declaration | 69, 75, 79 | the same, ending `pin another digest in the identifier` |

Any other exit code carries only its generic hint. In particular a set fetch that exits 65 gets no manifest-gone hint: a full vendor refuses a package whose content ocx cannot lay out where the `--manifest-only` run succeeded, and ocx's own text names the cause. rules_ocx does not retry it and does not change the fact; the publisher corrects the package.

`ocx.policy(allow_unverified = True)` is offered only as the last text of the hints for 69 and 79, never for a signature that does not verify (65) or a document (81).

### Offline

- A fact hit makes no request and runs no ocx.
- A set that vendors a digest needs the blobs, from the network or from `blob_dirs`.
- A fresh offline checkout of a `tag` declaration with no fact fails: ambient `OCX_OFFLINE` makes ocx refuse the tag resolve (81), and the resolve hint names the three fixes.
- An `index` declaration resolves from the snapshot with `--frozen`, and the set fetch leaves the snapshot bytes unchanged.

### Runfiles and Windows

The launcher finds its root through the runfiles tree and then the runfiles manifest (ADR 0002), so a Windows build needs neither `--enable_runfiles` nor `--windows_enable_symlinks` for a vendored tool. The target of a Windows update is the same `ocx.exe` with baked arguments; no batch wrapper exists. Windows behaviour of the update target is established only by the `deep:windows-update-target` task.

### C4 sketch

```text
Context
  user / CI ──bazel build──▶ Bazel ──fetch──▶ registry (OCI)
  user ──bazel run @hub//:update──▶ ocx (fetched, arguments and environment baked in)

Containers
  Bazel server   module extension `ocx`        reads facts, runs ocx on a miss, declares repos
                 set repo per platform         runs ocx vendor, generates BUILD from manifest.json
                 hub repo                      toolchains, ocx_tool targets, alias :update
                 ocx_update repo               one `ocx` target per updatable declaration
  Workspace      MODULE.bazel.lock (facts)     written only by Bazel
                 ocx.lock, index snapshot      written only by ocx
  ocx binary     @ocx_tool                     vendor, update --no-pull, index update

Components (rules_ocx)
  facts.bzl            kind, key, inputs, hit/miss, value encode/decode, snapshot walk
  extensions.bzl       per-kind resolve, RULES_OCX_UPDATE switch, result lines, resolve hints
  vendor_manifest.bzl  manifest parse, field-relation checks
  set_repo.bzl         vendor argv per kind, move top-level entries, cross_check, set-fetch hint
  hub.bzl              BUILD with alias :update
  update_repo.bzl      baked arguments, environment, eligibility
```

### Test plan

Unit tests (Starlark, pure functions):

- `ocx/tests/facts_test.bzl`: key, `v` and foreign-value misses, golden JSON per kind, pin and snapshot-path validation, the `RULES_OCX_UPDATE` switch (kind `tag` only), snapshot identity (a changed file, an added file, a removed file), the same-index check, resolve argv per kind, result lines.
- `ocx/tests/set_repo_test.bzl`: `cross_check` clauses and per-kind tails, vendor argv per kind, the set-fetch hint and its exit-code gating.
- `ocx/tests/update_repo_test.bzl`: argument quoting, baked environment, target content, eligibility (main repository, file names, one package).
- `ocx/tests/hub_test.bzl`: `update` is a reserved tool name; the alias is generated for an updatable hub only.

End to end (zot rig, `e2e/rbe/tests/test_package_lock.py`, `test_caches_facts.py`):

- a moved tag keeps the locked digests, under `--lockfile_mode=error`, with no request for the tag;
- a `pinned` image index digest vendors the leaf pins and builds after the index is deleted;
- under `error` a moved tag passes, and a run with `RULES_OCX_UPDATE` fails with Bazel's text; `refresh` makes no vendor call and `off` makes one per platform;
- a `tag` resolves on a fresh `OCX_HOME` (`--remote`); a platform without a build exits 79 with its text; a manifest-only success that a full vendor refuses (65) gets no manifest-gone hint; a deleted platform manifest gets it;
- a refreshed snapshot resolves again; a set fetch leaves the snapshot bytes unchanged; a missing tag row gives the index hint;
- `project` and `index` update targets move the lock or snapshot and the next Bazel command moves the fact; arguments after `--` follow the baked ones; a path with a space works; `tag`, `pinned` and dependency-module declarations have no target;
- the switch naming a project resolves nothing; the lock holds no trace of the switch and the warning is printed;
- the hub's tool finds its launcher record.

Platforms: `examples/cross_platform:manifest_runfiles_test` runs without a runfiles tree. The `deep:windows-update-target` task (`windows-update-target` in `taskfile.yml`) runs the update targets in workspace copies under a path with a space on `windows-latest`, and checks that a project update replaces `ocx.lock` with a file.

### Decided points

1. **How far a pin in `MODULE.bazel.lock` is trusted.** A pin is trusted like an `ocx.lock` pin. At build, the set's digest vendor runs the operator `[[trust.policy]]` of the config, and it reads no publishers from the index: a request that names a digest reads them from a committed copy of the package root, which a scratch `OCX_HOME` lacks. The publisher check of a `tag` declaration runs once, in the extension, when it resolves the tag (a miss or an update). The pin rule limits a tampered pin to another digest of the declared repository. It needs no further ocx requirement.

## Links

- [`adr_0002_vendor_tool_sets.md`](adr_0002_vendor_tool_sets.md): the vendor contract, the manifest and the launcher.
- [`adr_0001_policy-tag-and-env-classes.md`](adr_0001_policy-tag-and-env-classes.md): the env classes the update targets reuse.
- [The vendor model](../../docs/concepts/design.md)
- [Update locked tools](../../docs/guides/update-locks.md)
- https://bazel.build/external/extension, https://bazel.build/external/lockfile, https://bazel.build/rules/lib/globals/all#hash

---

## Changelog

| Date | Author | Change |
|------|--------|--------|
| 2026-12-15 | owner | Current record: lock facts version 1, update targets as the fetched `ocx`, ocx 0.7.0 only |
