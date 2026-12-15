# ADR: A root-only `ocx.policy` tag, and env vars classified once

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
**Domain Tags:** security, integration, infrastructure
**Supersedes:** N/A
**Superseded By:** N/A

## Context

ocx verifies signatures on a fetch. Verification attaches under a
`[[trust.policy]]` table of a `config.toml`, or under the publishers the index
lists for a package, which a per-registry `signatures` setting (`off`,
`if_declared`, `required`) governs. A project's own `ocx.toml` is never
consulted for either. Publishers count only from a committed copy of the
package root, and a fetch runs in a scratch `OCX_HOME` that holds none, so a
fetch that names a digest or reads a lock verifies nothing by default
(`docs/concepts/trust-and-config.md`, § What a fetch verifies). Two ambient
environment variables can weaken what a build verifies or accepts:

- `OCX_NO_VERIFY` turns signature verification off, for the packages of every
  registry and for the signed index catalog. Only a `signatures = "required"`
  that the system config locks for a registry refuses it, with exit 81
  (`no_verify_refused`).
- `OCX_ALLOW_YANKED` admits yanked releases. It is read from the environment
  alone, with no flag and no project-file setting.

Repository rules are unsandboxed and inherit the environment of whatever shell
or CI runner started Bazel. Forwarded as they are, an exported variable in a CI
image three layers up would decide whether a monorepo's tools are verified, and
nothing in `MODULE.bazel` would record it.

Separately, `ocx/private/repo_utils.bzl` has to answer, for every `OCX_*`
variable, whether it is forwarded, overridden by an attribute, fixed, or never
read. Four loose structures that each answer part of that question drift apart.

## Decision Drivers

- A security control must be declared where it is reviewable, in
  `MODULE.bazel` next to the dependency graph, not inherited from ambient state.
- Repository rules see the real environment; every variable that reaches ocx is
  either tracked (`getenv`, invalidating) or pinned. There is no third option
  that stays hermetic.
- Host config tiers stay first-class: fleet distribution is managed config and
  a system config that locks sections. A Bazel-side attribute is the additional
  route, for a repository that wants configuration in-tree.
- Extension impls stay a function of tags and of the inputs they record as facts
  (AGENTS.md invariant 3); all other env and host access belongs to repository
  rules.
- A tag class name, its attribute names and their defaults are a one-way door:
  they cannot be renamed after a release without breaking every consumer's
  `MODULE.bazel`.
- rules_ocx never re-implements ocx internals in Starlark (invariant 1): it
  passes variables and maps exit codes to hints, and verifies nothing itself.

## Industry Context & Research

**Research artifact:** `.agents/research/research_bazel-policy-surfaces.md`
**Trending approaches:** root-only tag classes gated on `module.is_root`
(rules_python, rules_go `go_sdk`, toolchains_llvm, rules_rust, rules_scala);
"default-plus-root-override", where the extension applies a safe default for
every module and only the root may loosen it (bazelbuild/bazel#22024).
**Key insight:** the ecosystem majority silently ignores a non-root
customization tag. The sibling `download` and `project` tags of this extension
`fail()` instead, and for a security policy a silent drop is the worse failure:
a dependency writing `ocx.policy(allow_unverified = True)` must stop the build,
not be ignored while its author believes it took effect.

## Considered Options

The decision has three axes: where the policy surface lives, what happens to the
ambient weakening variables, and how the host config files are tracked.

### Axis 1, Option A: attributes on the `ocx.download` tag

**Description:** `ocx.download` is root-only and at most one. Add
`allow_unverified` and `allow_yanked` to it.

| Pros | Cons |
|------|------|
| No new tag class; root-only and at-most-one already enforced | Conflates the CLI bootstrap with build policy: `ocx.download` answers "which ocx binary", not "what may this build install" |
| Smallest diff | Forces a root that wants only a policy to opt into the bootstrap tag, whose other attributes (`version`, `triple`, `dist_manifest`) then read as deliberate pins |
| | The one-way door lands on the wrong tag |

### Axis 1, Option B: a root-only `ocx.policy` tag class (chosen)

**Description:** `ocx.policy(allow_unverified = False, allow_yanked = False)`;
root module only, at most one per build. The extension threads the resolved
values into every set repository it declares (the hub runs no ocx and gets none).

| Pros | Cons |
|------|------|
| Names the concern: one tag, one question ("what may this build install") | A new public tag class: a one-way door on the name and the attribute names |
| Root-only matches who owns the answer: the workspace, not a dependency | A root that declares no policy still gets the defaults, so the tag is invisible in most builds (the defaults are the safe ones) |
| Applies to `ocx.package` tags declared by dependencies, which ambient env handles worst | No per-package exception (a root-settable per-tag override is additive later, not a one-way door) |
| A later knob is a new attribute with a safe default | |

### Axis 1, Option C: per-tag attributes on `ocx.project` and `ocx.package`

**Description:** No root policy; each tag carries its own `allow_unverified`
and `allow_yanked`.

| Pros | Cons |
|------|------|
| Finest granularity | `ocx.package` is not root-only: a dependency could loosen its own package and the root would have no veto |
| No new tag class | The same policy repeats on every tag, and drift between them is silent |
| | No single place a reviewer can read the build's posture from |

### Axis 2, Option D: forward the ambient weakening variables

**Description:** Put `OCX_NO_VERIFY` and `OCX_ALLOW_YANKED` on the `getenv`
list next to the other site variables.

| Pros | Cons |
|------|------|
| No attribute surface | An exported variable in a CI image silently decides verification for every build on that runner |
| Tracked, so a change invalidates the fetched repositories | Tracked and wrong is still wrong: invalidation records that the answer changed, never that it was weakened |
| | Two builds of one commit on two machines can differ in what they verified, with nothing in the sources to explain it |

### Axis 2, Option E: explicit-only, written from the attributes (chosen)

**Description:** Both variables are never read with `getenv`. Every ocx
invocation carries both, written from the resolved `ocx.policy` (`"1"` when the
attribute is set, `"0"` otherwise). The written `"0"` is what shadows an
ambient `1`. No verify flag is put on an argv: `OCX_NO_VERIFY` is ocx's
documented equivalent of `--no-verify`.

| Pros | Cons |
|------|------|
| The build's posture is a function of the sources alone | An operator who relies on an exported variable must edit `MODULE.bazel`: a visible, reviewable edit, which is the point |
| Deterministic across machines, CI runners and remote executors | |
| Two variables leave the invalidation surface | |

### Axis 3, Option F: leave config files untracked

**Description:** Forward `OCX_CONFIG` and let ocx read the host tiers without
telling Bazel.

| Pros | Cons |
|------|------|
| Nothing to hand-construct | Editing a host config, or creating one that did not exist, never refetches; a build keeps the old posture until `bazel fetch --force` |

### Axis 3, Option G: watch the tiers ocx would load (chosen)

**Description:** `make_ocx_env()` registers each config file ocx reads with
`ctx.watch()`, present or absent, so creating or editing one refetches.

| Pros | Cons |
|------|------|
| A changed operator policy reaches the next build | The tier paths are hand-constructed from ocx's layout: no ocx command reports them, so the watch fails open if ocx relocates a file |
| Absence is watched too | |

## Decision Outcome

**Chosen Option:** Option B (a root-only `ocx.policy` tag class), Option E
(explicit-only weakening variables) and Option G (watch the config tiers).

**Rationale:** Neutralizing the ambient variables removes the only way to
answer the question, so the answer must move somewhere declared; a root-only
tag is the one place in a bzlmod graph where the workspace owner, and only the
workspace owner, can answer it, including for `ocx.package` tags a dependency
declared. Option A would have enforced root-only for free but filed "what may
this build install" under the bootstrap tag for good. Option C hands the answer
to whoever wrote the dependency.

The attribute is `allow_unverified` (default `False`), not `verify` (default
`True`). rules_ocx cannot enable verification, because ocx attaches it only
under an operator `[[trust.policy]]` or the publishers an index lists, so a
`verify = True` attribute would read as a guarantee it cannot make. `allow_unverified` states what is true and pairs with
`allow_yanked` as two default-off weakening opt-ins. With the defaults the tag
declines to disable verification; where nothing asks for verification, a
fetch of a lock or a digest included, it changes nothing.

A non-root or duplicate `ocx.policy` tag `fail()`s before any repository is
declared. This departs from the ecosystem majority and follows the sibling
tags; for a security surface a loud stop beats a quiet drop. `resolve_policy()`
is a pure reducer that returns the error, so the extension fails in one place.

**The env table.** `OCX_ENV_CLASSES` in `ocx/private/repo_utils.bzl` holds every
`OCX_*` key a repository rule or the extension sets or forwards, one row each,
in one of four classes:

- *site*: forwarded verbatim and `getenv`-tracked (mirrors, insecure
  registries, offline, frozen, remote, jobs, index, default registry, managed
  config, extra CA certificates).
- *translucent*: ambient unless a tag attribute overrides it (`OCX_CONFIG` from
  `config`, `OCX_NO_CONFIG` from `no_config`). `OCX_CONFIG` is a path list
  (`:` on Unix, `;` on Windows), each entry required to be absolute and watched.
- *explicit*: never read from the environment; written from the resolved
  policy (`OCX_NO_VERIFY`, `OCX_ALLOW_YANKED`).
- *pinned*: a fixed value on every invocation (`OCX_PROJECT` empty, `OCX_QUIET`
  `0`, `OCX_NO_PROJECT` `1`, `OCX_NO_CONFIG_REFRESH` `1`). `OCX_QUIET=0` shadows
  an ambient value that would drop the stdout report; the one report rules_ocx
  reads from stdout is `ocx version` (the local-binary check), and the manifest
  is a file. A new ocx variable is one row plus its class.

`no_config` blanks the rows flagged hermetic (`OCX_CONFIG`) because
`OCX_NO_CONFIG=1` alone does not prune an inherited `OCX_CONFIG`; the `config`
attribute then reinstates the file the caller asked for. `OCX_HOME` is absent
from the table: it is always a fresh scratch directory inside the repository or
extension working directory, so the client's own store never reaches a fetch.

**Who builds which environment.** Repository rules run `make_ocx_env()`: pinned
rows, then the site and translucent rows read with `getenv`, then the
attributes, then the policy pair last. The extension reads no variable of the
table: its `ocx vendor --manifest-only` run takes the pinned and explicit rows
and the tag's `config` and `no_config` (`manifest_env()`), and inherits the rest
of the process environment through `module_ctx.execute`, so routing
configuration and credentials reach it. Any difference they cause in the tool
list is caught by the set repository's cross-check. The baked update targets
carry the pinned rows, `OCX_NO_CONSENT=1`, the policy pair and the tag's
`config` and `no_config` (`update_env()`); they run in the user's own
`OCX_HOME`.

**Trust material is config, not an attribute.** A Sigstore trusted root is
pinned with a `[sigstore."<fulcio host>"]` table in the file the `config`
attribute names, which rules_ocx passes to ocx by path and watches. A table the
system config locks outranks lower tiers. No `OCX_*` variable naming a trusted
root is read by any command a rule runs, so the table has no row. "A function of
the sources alone" therefore applies to the weakening knobs; configuration is
translucent by design, with the host's own tiers authoritative unless the root
pins it in-tree.

**How config tiers are watched.** ocx loads, lowest precedence first: the system
file, the user file, `$OCX_HOME/config.toml`, the managed-config snapshot, the
`OCX_CONFIG` entries. `ambient_config_paths()` returns the system and user files
for the host: the system file is `/etc/ocx/config.toml` on Linux and macOS and
`%ProgramFiles%\ocx\config.toml` on Windows (`C:\Program Files` when
`ProgramFiles` is unset, empty or POSIX-absolute); the user file is
`<config dir>/ocx/config.toml`. The `$OCX_HOME` tiers are not watched: the
scratch home means they never exist at fetch time. Under `no_config` (the
attribute or an ambient `OCX_NO_CONFIG=1`) ocx still loads the system file and
keeps the sections it locks, so only the system path is watched. A path that is
not absolute on the host is skipped rather than passed to `ctx.watch()`. The
extension watches no ambient config (invariant 3).

Verification stays entirely inside ocx. rules_ocx passes variables and maps the
resulting exit codes to hints; it never touches Sigstore, TUF or Rekor.
`allow_unverified` applies to every registry of the build. It turns off the
signature check of every package, every refusal that check raises and the
signature check of the index catalog, and a hint offers it only last, after the
fix.

Bootstrap mirror knobs (`OCX_INSTALL_DIST_URL`, `OCX_INSTALL_MIRROR_URL`) stay
env-only. They are site settings, a corporate mirror is per machine and not per
`MODULE.bazel`, and the official installers expose exactly these variables.

### Consequences

**Positive:**

- What a build verifies and accepts is readable from `MODULE.bazel` and
  diffable in review.
- Two machines fetching the same commit make the same weakening decisions.
- One table replaces four structures, so a new ocx variable is one row plus its
  class.
- A dependency attempting to loosen policy stops the build with a message
  naming the module.
- Editing or creating a watched config file refetches.

**Negative:**

- `OCX_ALLOW_YANKED` and `OCX_NO_VERIFY` do not work as ambient escape hatches;
  an operator writes `ocx.policy(allow_yanked = True)` or
  `ocx.policy(allow_unverified = True)`.
- A tag class name and two attribute names are public API and cannot be renamed
  inside a major line.
- `ocx.policy()` with defaults does not enable verification; it refuses to
  disable it. This is inherent to ocx's design and is stated in the attribute
  doc.
- `no_config = True` prunes the user, home and managed tiers, where a user's
  `[[trust.policy]]` or `signatures` setting lives, and keeps the sections the
  system config locks and the `config` file. A build that relies on a policy
  puts it in the `config` file. `no_config` does not switch verification
  off: the default `signatures` rule, a locked system section and the `config`
  file still apply.
- `allow_unverified` is all or nothing for the build. A `signatures =
  "required"` that the system config locks for a registry refuses it (81). A
  locked `[[trust.policy]]` and a locked `index_signature` do not.
- A fact computed under `allow_unverified` decides only the tool names, because
  verification runs at every set fetch and the fact key does not cover the
  policy.

**Risks:**

- *The config watch fails open.* Tier paths are hand-constructed; if ocx moves a
  file the watch silently covers nothing. Mitigation: `.claude/rules/starlark.md`
  names the carve-out, and the `update-dist` skill re-verifies the layout on
  every ocx bump.
- *Transport and trust variables stay ambient.* `OCX_MIRRORS`,
  `OCX_INSECURE_REGISTRIES` and `OCX_EXTRA_CA_CERTS` can route a fetch at a host
  of the environment's choosing; so can the proxy variables (`HTTPS_PROXY`,
  `HTTP_PROXY`, `ALL_PROXY`, `NO_PROXY`), and on Linux `SSL_CERT_FILE` /
  `SSL_CERT_DIR` change the host trust store. Bazel does not know the last two
  groups, so a change does not refetch. Mitigation: digest-pinned references, and a system config that
  locks the host settings, which `no_config` keeps.
- *An ambient `OCX_CONFIG` or user config can supply a `[sigstore]` table.*
  Mitigation: `no_config = True` with a `config` file that carries the table.

## Non-Functional Requirements

| Axis | Impact of this decision |
|---|---|
| Scalability | Not affected. No additional subprocess. |
| Availability | Not affected by the tag. Where the operator enables verification, a transparency log that does not answer is exit 75 and retried; one that refuses its key is 69. |
| Latency | A signature check per vendored package, inside ocx; unchanged when no policy is configured. |
| Security | The point of the ADR: two weakening variables are removed from the ambient surface, and the config files that carry operator policy are watched. |
| Cost | Not affected. |
| Operability | One line in `MODULE.bazel` loosens a build. `bazel fetch --force` is the answer after a credential change (`OCX_AUTH_*` cannot be enumerated). |

## Technical Details

### Architecture

```
MODULE.bazel
  ocx.policy(allow_unverified, allow_yanked)         [root only, at most one]
        |  resolve_policy()  (pure; returns an error string, the extension fail()s)
        v
  _ocx_impl --+--> set repositories (project / package)   make_ocx_env()
              |                                            OCX_ENV_CLASSES
              +--> manifest facts (module_ctx)            manifest_env()
              +--> update targets (@<hub>//:update)       update_env()

  OCX_ENV_CLASSES
    explicit     OCX_NO_VERIFY, OCX_ALLOW_YANKED        from the policy, ambient ignored
    translucent  OCX_CONFIG, OCX_NO_CONFIG              attribute, else ambient (+ watch)
    site         OCX_MIRRORS ... OCX_EXTRA_CA_CERTS     ambient, getenv-tracked
    pinned       OCX_PROJECT, OCX_QUIET, OCX_NO_PROJECT,
                 OCX_NO_CONFIG_REFRESH                  fixed values
```

### API Contract

```python
ocx.policy(
    allow_unverified = False,   # OCX_NO_VERIFY, attribute-only
    allow_yanked = False,       # OCX_ALLOW_YANKED, attribute-only
)
```

### Data Model

One table in `repo_utils.bzl`, keyed by variable name. Each row carries its
class, the attribute that overrides it (translucent, explicit), the fixed value
it writes (pinned), whether it is a watched path or path list, and whether
`no_config` blanks it.

## Validation

- Guard tests are seen red before the guard exists (`.claude/rules/starlark.md`).
- `bazel test //...`: unit tests and docs freshness.
- `task verify`: lint, unit tests and the examples against the live registry.
- No ambient variable can weaken a fetch; no ocx internals are re-implemented
  in Starlark.

## Links

- Related ADR: [adr_0002_vendor_tool_sets.md](adr_0002_vendor_tool_sets.md),
  [adr_0003_package_locking.md](adr_0003_package_locking.md)
- Research: `.agents/research/research_bazel-policy-surfaces.md`
- `is_root` semantics: https://github.com/bazelbuild/bazel/discussions/22024

---

## Changelog

| Date | Author | Change |
|------|--------|--------|
| 2026-12-15 | architect | Current decision record |
