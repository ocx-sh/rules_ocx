# ADR: Build tool sets from `ocx vendor`

## Metadata

**Status:** Accepted
**Date:** 2026-12-15
**Deciders:** owner
**Issue/Ticket:** N/A
**Related PRD:** N/A
**Architectural Conventions:**
- [x] Decision follows this project's stated architectural conventions /
      golden path
- [ ] OR the deviation is justified in the Rationale section below
**Domain Tags:** integration, infrastructure
**Supersedes:** N/A
**Superseded By:** N/A

## Context

rules_ocx provisions tools through the `ocx` binary and never re-implements OCX internals in Starlark.
A tool must run in a local action and on a remote executor that has no network, no `ocx` and no `OCX_HOME`.
The ruleset needs one stable thing to read from `ocx`, so that a change in how `ocx` stores packages or reports state cannot break it.

`ocx vendor` writes that thing for one platform: the package files, one native launcher per tool and a `manifest.json` (`schema_version` 1).
The manifest is the inspect report for the selection plus a `vendor` object that says what was written to disk.
It lists the packages, the tools, the symlinks and hard links, the launchers and the platform.

`ocx vendor` and `ocx package vendor` are experimental in ocx 0.7: they may change in any 0.7.x release, and the manifest carries no compatibility baseline.
rules_ocx therefore keeps an exact `ocx` pin and re-checks its manifest reader on every `ocx` bump.

## Decision Drivers

- Remote execution: actions carry their inputs and run nothing else.
- One document to parse, versioned, instead of several command reports.
- Reproducibility: the tool list is a function of `ocx.lock`, of an index snapshot, of a digest-pinned identifier, or of the platform manifest digests a fact records for a tag ([ADR 0003](adr_0003_package_locking.md)).
- Bazel 9 is the floor; module facts need it.

## Considered Options

### Option 1: Vendor, then read the manifest

**Description:** A set repository runs `ocx vendor` for its platform and generates its `BUILD.bazel` from `manifest.json`.
The extension computes the tool list once per tag and platform with `ocx vendor --manifest-only` and stores it as a fact in `MODULE.bazel.lock`.

| Pros | Cons |
|------|------|
| Actions need no `ocx`, no network, no home | A set repository holds a full copy of its packages |
| One versioned document is the whole contract | Needs an `ocx` release with `ocx vendor` |
| Facts make a locked checkout run no `ocx` at analysis | Facts must be recomputed when the lock changes |

### Option 2: Launch through `ocx` at action time

**Description:** Each tool is a launcher that starts `ocx exec` at run time and lets `ocx` resolve and provision on demand.

| Pros | Cons |
|------|------|
| Small repositories | Every executor needs `ocx`, a home and the network |
| | Not usable under remote execution |

## Decision Outcome

**Chosen Option:** Option 1.

**Rationale:** It is the only option under which an action needs nothing from the executor except its inputs, and it reduces the dependency on `ocx` to one document.

### Consequences

**Positive:**
- Remote execution works, and a digest-pinned tool gives the same action key on every machine.
- The ruleset parses `manifest.json` and no other `ocx` output.
- `ocx` runs only when Bazel fetches a repository, and when a user runs an update target.

**Negative:**
- The supported `ocx` is 0.7.0 and later (`MIN_OCX_VERSION`). Nothing else is supported.
- A Windows set cannot carry symlinks, because Bazel declares none there; a manifest that lists one on a Windows platform fails the fetch.
- Empty directories of a package are not visible to actions on a remote executor.

**Risks:**
- A manifest with another `schema_version` fails the fetch and names both sides.
- The vendor commands may change in a 0.7.x release. The exact pin and the reader check on every bump contain this.
- The ruleset hard-codes the config paths it watches, and a relocated path fails open; the `update-dist` skill lists them for every bump.

## Technical Details

### Contract

- A project runs `ocx vendor -o <dir> -p <platform> --symlink-mode skip --hardlink-mode copy [-g …] [names…]`; a package runs `ocx package vendor` with the same flags and the identifier. `--manifest-only` replaces the two link flags, because `ocx` refuses them beside it. A package declared by tag without an index, or by digest, is vendored as `repo@<platform manifest digest>` from its fact ([ADR 0003](adr_0003_package_locking.md)); the extension adds `--remote` to a tag's `--manifest-only` run, so a tag resolves on a fresh `OCX_HOME`.
- Each tag declares a hub repository named by the tag and one set repository per entry of `platforms`.
- `manifest.json` is the one file name rules_ocx knows. The set repository moves every top-level entry of the output directory into the repository and takes every path from the manifest: `vendor.launchers[].launcher_path` and `record_path`, and `vendor.packages[].package_dir`, `content_dir`, `entrypoints_dir`, `symlinks[]` (`path`, `link_target`) and `hardlinks[]` (`files`). It derives no `.exe`, no record name and no directory name.
- The manifest holds no list of the files it wrote. The set repository finds them by walking `l/` and `p/` with `readdir`, the one layout fact it relies on. Launchers and their records sit under `l/`, package content under `p/<HEX16>/c/` and entry-point launchers under `p/<HEX16>/e/`.
- Every path of the manifest is untrusted input. A path must be a relative, label-safe ASCII path without an empty, `.` or `..` segment (and, on Windows, without a device name or a trailing dot or space). A content directory lies inside its package directory, a record lies beside its launcher, and a symlink lies inside its content directory with a target that stays inside it, also through other declared links. A launcher or record the walk did not find, a symlink path that collides with a walked file, and a dangling link fail the fetch.
- Link contract: `--symlink-mode skip --hardlink-mode copy`. A set holds real files only. A remote upload of a source directory follows links and sends copies, so a link `ocx` wrote into the repository would reach the executor as a copy or dangle. The symlinks are declared back from `vendor.packages[].symlinks` (see Runfiles).
- Bazel-reserved file names (`BUILD`, `BUILD.bazel`, `MODULE.bazel`, `REPO.bazel`, `WORKSPACE`, `WORKSPACE.bazel`, `WORKSPACE.bzlmod`) cannot be source files of a package. The set repository moves each to `_ocx_reserved/<n>` and restores it as an output at its original path. `_ocx_reserved` is rules_ocx's own stash name; a vendored tree that already holds one fails the fetch.
- Each launcher has a launch record `NAME.launch` beside it (`vendor.launchers[].record_path`). The launcher reads its record, applies the environment the record lists and starts the binary. It needs no shell, no `ocx`, no `OCX_HOME` and no network.
- Verification stays with `ocx`: signatures, `[[trust.policy]]` and the policy tag decide inside the vendor call. rules_ocx never reads the registry itself.

### Cross-check

Each set repository compares its manifest with the fact recorded at module resolution: the platform, the `[name, kind]` rows of `closure.surface.interface` (`binaries[].name` and `entrypoints[].name`) and, when the fact records one, the root platform manifest digest (`packages[].digest`). A difference fails the fetch and names the fix for the declaration kind. The pins hold the platform manifest digest, never the image index digest. The first `resolution.chain[]` entry with `role` `image_index` gives the index digest, which only the same-index check of a `tag` declaration reads, and nothing stores it.

### Runfiles

Decision: the launcher finds its root through the runfiles tree and, where Bazel builds none, through the runfiles manifest.

Why the lookup goes through runfiles at all:

- In a `processwrapper-sandbox` action the set exists only under `TOOL.runfiles/`; `external/SET` is absent (`observed`, ocx research `research_launcher-atomic-publish-and-runfiles.md` § 5).
- The source tree of the set repository is incomplete. Links are generated outputs declared in the set's own package (`ocx/private/set_rules.bzl`) with `declare_symlink`, never as `root_symlinks` of another repository's rule, which crashes Bazel 9.2.0 in the exec configuration. A launcher started from the source tree misses them: `npm` and `npx` fail with exit 74 there (`observed`, same § 5). Reserved files exist only in the outputs too.
- Bazel offers no documented way for a prebuilt program to learn its repository directory at run time (https://bazel.build/external/extension).

How the launcher looks:

1. It finds its record `NAME.launch` beside the path it was started by.
2. It takes a candidate root, in this order: the root the started path implies, the entries of `<started>.runfiles`, the entries of `$RUNFILES_DIR` when the started path lies under it, and the roots named by a runfiles manifest (`<started>.runfiles/MANIFEST`, `<started>.runfiles_manifest`, `$RUNFILES_MANIFEST_FILE`).
3. It accepts a candidate only when every package directory its record names exists under it and the candidate holds a byte-identical record, so it never picks another set's tree.
4. With no accepted candidate it exits 78 and names the candidates it rejected.

What the lookup costs (`observed`, Bazel 9.2.0, same § 5): 7 file system calls in-tree and 14 through the hub path. Over 300 runs of `jq --version` the median was 1,059 µs in-tree, 1,140 µs through the hub and 489 µs for the binary started directly; the research puts the cost of the lookup at about 75 µs. For node the difference is inside the noise.

Windows: `--enable_runfiles` defaults to off there, and only the manifest is written (ocx research `research_bazel-extension-facts-lock.md` § 5). With the manifest lookup a Windows build needs neither `--enable_runfiles` nor `startup --windows_enable_symlinks` for a vendored tool. The Windows leg of the deep tier proves it by running `examples/cross_platform:manifest_runfiles_test` with `--noenable_runfiles`. rules_ocx's own `.bazelrc` keeps both lines for its `sh_test`s.

## Links

- [`adr_0001_policy-tag-and-env-classes.md`](adr_0001_policy-tag-and-env-classes.md): the policy tag and the env classes.
- [`adr_0003_package_locking.md`](adr_0003_package_locking.md): the facts, the update targets and the lock of each declaration kind.
- [The vendor model](../../docs/concepts/design.md)
- [`AGENTS.md`](../../AGENTS.md)

---

## Changelog

| Date | Author | Change |
|------|--------|--------|
| 2026-12-15 | owner | Initial record |
