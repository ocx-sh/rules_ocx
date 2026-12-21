<!-- doc_type: readme -->
# rules_ocx

Bazel module extension that provisions development tools through
[OCX](https://ocx.sh), the OCI-backed package manager. It vendors each tool
set with `ocx vendor`. Tools run as ordinary Bazel targets in local actions
and on remote executors that have no network and no `ocx`.

rules_ocx deliberately **never re-implements OCX internals in Starlark**. All
resolution goes through the `ocx` binary. The one `ocx` document it parses is
the `manifest.json` that `ocx vendor` writes. The durable contracts are the
`ocx.lock` digests and the OCI manifests.

## Requirements

- Bazel 9. The module declares `bazel_compatibility = [">=9.0.0"]`.
- ocx 0.7.0 or newer. rules_ocx downloads a pinned `ocx` itself and runs `ocx vendor` for every set.
- On Windows, long paths matter: see
  [Windows: path length](docs/guides/windows-path-length.md). A build needs no
  `--enable_runfiles`, because the launcher also reads the runfiles manifest.
- `platforms` on every `ocx.project` and `ocx.package` tag.

## Quick start

```starlark
# MODULE.bazel
bazel_dep(name = "rules_ocx", version = "0.5.1")

ocx = use_extension("@rules_ocx//ocx:extensions.bzl", "ocx")

# Flagship: provision the workspace toolchain from ocx.toml + ocx.lock.
ocx.project(
    name = "tools",
    ocx_toml = "//:ocx.toml",
    ocx_lock = "//:ocx.lock",
    platforms = [
        "darwin/arm64",
        "linux/amd64",
        "windows/amd64",
    ],
)

# Ad-hoc: a single package, digest-pinned.
ocx.package(
    name = "jq",
    package = "ocx.sh/jqlang/jq:latest@sha256:c295300441831e002c0ba54df8e6126cdd4064c63be2464bdc6b68d0012beec6",
    platforms = [
        "darwin/arm64",
        "linux/amd64",
        "windows/amd64",
    ],
)

use_repo(ocx, "jq", "tools")

register_toolchains(
    "@jq//:all",
    "@tools//:all",
)
```

```starlark
# BUILD.bazel
genrule(
    name = "pretty",
    srcs = ["data.json"],
    outs = ["pretty.json"],
    cmd = "$(location @jq//:jq) . $< > $@",
    tools = ["@jq//:jq"],
)

sh_test(
    name = "lint",
    srcs = ["lint_test.sh"],
    data = ["@tools//:shellcheck"],
    env = {"SHELLCHECK_BIN": "$(location @tools//:shellcheck)"},
)
```

`platforms` names every platform an action may execute on, spelled as the
lock keys it. Each one must be a platform the lock serves, or the build fails
and names the platform. A build fetches only the set of the platform it
executes on.

Every executable the selected tools declare becomes a target `@<name>//:<tool>`
of the hub. The files of each platform are in the set repository
`@<name>_<platform>`, for example `@tools_linux_amd64//:set`. Every character
that is not a lowercase letter or digit becomes `_`.

A tag vendors the groups it names as one set. Every action that uses one of
its tools keys on the whole set. Declare one `ocx.project` tag per group a
target needs, so that a change to an unrelated group leaves its key alone.

## How it works

The whole model is on one page: [The vendor model](https://ocx.sh/integrations/bazel/concepts/design/).

1. The `ocx` extension creates `@ocx_tool` by downloading the **pinned** ocx
   release listed in the vendored [`dist/dist.json`](dist/dist.json) snapshot
   of `https://setup.ocx.sh/dist.json` (sha256-verified).
2. For each tag, the extension runs `ocx vendor --manifest-only` once per
   platform and records which tools exist as a fact in `MODULE.bazel.lock`.
   While the fact is current it runs no `ocx` and makes no request.
3. Each set repository runs `ocx vendor` for its platform into a fresh scratch
   `OCX_HOME` and generates its `BUILD.bazel` from `manifest.json` alone. The
   hub declares one toolchain per platform and one `ocx_tool` per tool.
4. A launcher is a native program, not a script. It applies the package
   environment and starts the binary. It needs no shell, no `ocx` and no
   network, so it runs on a remote executor that has none of them.

## Corporate mirrors

Guide: <https://ocx.sh/integrations/bazel/guides/offline-mirror/>.

Same knobs as the [setup.ocx.sh installer](https://github.com/ocx-sh/setup.ocx.sh),
honored by the repository rules:

| Env var | Effect |
| --- | --- |
| `OCX_INSTALL_DIST_URL` | Fetch the release manifest from your mirror instead of the vendored snapshot. The mirrored manifest is itself verified when it is named `<sha256>.json` (the form the setup.ocx.sh installers write); any other name is fetched unverified. |
| `OCX_INSTALL_MIRROR_URL` | Rewrite the ocx binary download to `<mirror>/<tag>/<filename>`. The artifact sha256 is enforced either way. A mirror can move bytes, not change them. |
| `OCX_INSTALL_BINARY`, `OCX_INSTALL_BINARY_SHA256` | Use a local `ocx` binary instead of a release. Both are required together. A wrong digest fails the fetch, and the binary must meet the [minimum `ocx`](#requirements). Pass them with `--repo_env` and `--lockfile_mode=off`. |
| `OCX_MIRRORS` | JSON map `{"ocx.sh": "https://mirror.corp/ocx"}`. Package pulls go to the mirror. `ocx.lock` digests stay keyed to the upstream host, so lockfiles are portable. |
| `OCX_INSECURE_REGISTRIES` | Allow plain-HTTP mirrors (comma list). |
| `OCX_AUTH_<REGISTRY>_{TYPE,USER,TOKEN}` | Registry credentials (also: docker config). Not enumerable by Bazel, so run `bazel fetch --force` after changing auth. |

Passed through to repo rules as well:
`OCX_INDEX`, `OCX_OFFLINE`,
`OCX_FROZEN`, `OCX_REMOTE`, `OCX_JOBS`, `OCX_DEFAULT_REGISTRY`, `OCX_CONFIG`,
`OCX_NO_CONFIG`, `OCX_MANAGED_CONFIG`
and `OCX_EXTRA_CA_CERTS` (extra TLS roots, for
example a corporate proxy CA). Together with `OCX_MIRRORS` and
`OCX_INSECURE_REGISTRIES` above, that is the whole forwarded set. `OCX_HOME` is
never forwarded: every `ocx` run of the extension and the repository rules gets
a fresh scratch `OCX_HOME`. The [update targets](docs/guides/update-locks.md)
run in your own.

`OCX_CONFIG` must be **absolute**. A repository rule runs from
Bazel's own working directory, so a relative value names a different file than
it does in your shell. Bazel cannot watch it. It is refused rather than
forwarded unwatched. `OCX_CONFIG` is a list separated like `PATH` (`:` on Unix,
`;` on Windows); every entry must be absolute and is watched.

`OCX_NO_VERIFY` and `OCX_ALLOW_YANKED` are **not** among them. Those two knobs
are never read from the environment. They are written on every invocation, so
an exported value cannot switch verification off or let a yanked package through.
Ask for either explicitly with `ocx.policy(...)` below.

`OCX_MIRRORS`, `OCX_INSECURE_REGISTRIES` and `OCX_EXTRA_CA_CERTS` redirect or
weaken the transport. So do the variables no table lists, which `ocx` inherits
from the Bazel process: the proxy variables (`HTTPS_PROXY`, `HTTP_PROXY`,
`ALL_PROXY`, `NO_PROXY` and their lower-case spellings) change the route of a
fetch, and on Linux `SSL_CERT_FILE` and `SSL_CERT_DIR` change the host trust
store `ocx` reads. A change to one does not refetch, because Bazel does not
know it. Pin digests (`ocx.lock`, or an `@sha256:` reference) to close that.

`OCX_PROJECT`, `OCX_QUIET`, `OCX_NO_PROJECT`
and `OCX_NO_CONFIG_REFRESH` are
deliberately *not* passed through. Each carries a fixed value on every
invocation. Project context comes from the explicit `--project` flag. An
ambient `OCX_QUIET` would drop the stdout report, and the one report rules_ocx
reads from stdout is the `ocx version` of a local binary. `OCX_NO_PROJECT`
closes the directory walk a fetch would otherwise run from Bazel's own working
directory.

`OCX_NO_CONFIG_REFRESH=1` keeps the background managed-config refresh off, so
a fetch never changes the managed tier.

## Weakening posture: `ocx.policy`

Guide: <https://ocx.sh/integrations/bazel/concepts/trust-and-config/>.

```starlark
# MODULE.bazel: root module only, at most one tag; every attr defaults off.
ocx.policy(
    allow_unverified = True,       # OCX_NO_VERIFY=1 on every ocx call
    allow_yanked = True,           # OCX_ALLOW_YANKED=1
)
```

With no tag the defaults apply and nothing is loosened. The tag cannot *enable*
verification. A non-root or duplicate tag fails the build before any
repository is declared.

Root-only governs the **tag**. The same two attrs also sit on the public
`ocx_set_repo` rule in `//ocx:defs.bzl`. A module that declares that rule
directly, instead of going through this extension, sets its own posture.

`allow_unverified` writes `OCX_NO_VERIFY=1` on every `ocx` call. For every
registry of the build it turns off the signature check of every package (the
publishers an index lists and every `[[trust.policy]]`), every refusal that
check raises (`signatures = "required"` included, unless the system config locks
it) and the signature check of the index catalog (an `index_signature =
"enforce"` refusal included). One setting stops it. A system config that sets
`signatures = "required"` for a registry makes `ocx` refuse it with exit 81
(`no_verify_refused`). Only the value `required` counts, and only from the
system config, where `ocx` locks it. The same value in a user, `$OCX_HOME` or
`OCX_CONFIG` file is not locked, so `allow_unverified` overrides it. A locked
`[[trust.policy]]` and a locked `index_signature` do not stop it.

### What a fetch verifies

`ocx` verifies a package under a `[[trust.policy]]` whose `scope` covers it, or
under the publishers the index lists for it, which the registry's `signatures`
setting governs (`if_declared`, the default, checks a package that lists
publishers; `required` refuses one that lists none; `off` skips the check). The
publishers count only from a committed copy of the package root, and a request
that names a digest reads that copy alone. A fetch runs in a scratch
`OCX_HOME` that holds none, so by kind:

- `project` and `package` with a digest: the default verifies nothing, and
  `required` refuses every package with exit 81.
- `package` with a tag: the extension checks the publishers once, when it
  resolves the tag. The set fetch names the digest and does not, so `required`
  refuses it with exit 81.
- `package` with `index`: the roots committed in the snapshot count. The default
  checks a package whose root lists publishers, and `required` refuses one whose
  root lists none.

A `[[trust.policy]]` verifies every kind. Put it in the file `config` names, and
add `no_config = True` so that no user or home config supplies a policy beside it:

```toml
# ocx-config.toml, named by config = "//:ocx-config.toml"
[[trust.policy]]
scope = "ocx.sh/acme/*"
signers = [{ kind = "key", key_pem = "-----BEGIN PUBLIC KEY-----\n...\n-----END PUBLIC KEY-----\n" }]
```

[Trust and config](docs/concepts/trust-and-config.md#what-a-fetch-verifies)
holds the table and the exit codes.

## Managed config

Guide: <https://ocx.sh/integrations/bazel/concepts/trust-and-config/>.

ocx layers its configuration system, user, `$OCX_HOME/config.toml`,
managed-config snapshot, `OCX_CONFIG` and `--config`. The repository rules run
inside that chain rather than around it. Whatever mirrors and
registries your system and user config declare apply to the fetch. The
`$OCX_HOME` tiers of your machine do not, because every fetch run has a scratch
home.

Because Bazel can only invalidate on inputs it knows, a set repository
**watches every config file ocx would discover**, including the ones that do
not exist yet: the system file of the OS, the user file and every entry of an
ambient `OCX_CONFIG`. Creating a user config file refetches the set
repositories. That is deliberate: a config edit that changes what a fetch
resolves must not survive as a stale cache entry. Under `no_config` (the attr,
or an ambient `OCX_NO_CONFIG`) the system file stays watched, because ocx still
loads it. [The config chain](docs/concepts/config-chain.md#the-config-chain)
names the paths per OS.

Two attrs on both `ocx.project()` and `ocx.package()` take the host out of the
loop:

```starlark
ocx.project(
    name = "dev_tools",
    ocx_toml = "//:ocx.toml",
    ocx_lock = "//:ocx.lock",
    platforms = ["linux/amd64"],
    config = "//:ocx-config.toml",  # committed site config
    no_config = True,               # ignore the discovered tiers
)
```

`config` sets `OCX_CONFIG` and overrides an ambient one. `no_config` sets
`OCX_NO_CONFIG=1`, which drops the user, `$OCX_HOME` and managed tiers and
every section of the system config that it does not lock. A `[[trust.policy]]`
or `signatures` setting in a dropped tier goes with it. `no_config` keeps an
explicit `config`, and it blanks an ambient `OCX_CONFIG`. Together the two attrs
are the hermetic pattern: the build reads the file you committed, plus whatever
the system config locks. A build that relies on a policy puts it in the `config`
file.

**Pinning a Sigstore trusted root.** ocx takes the trusted root of a verifying
fetch from a `[sigstore."<fulcio host>"]` table in its config tiers. Every fetch
run has a scratch `$OCX_HOME`, so its `sigstore/trusted-root.json` convention
file never exists. A build pins the root in the file `config` names:

```toml
# ocx-config.toml, named by config = "//:ocx-config.toml"
[sigstore."fulcio.sigstore.dev"]   # or your own Fulcio host
trusted_root_json = '''{ ...the trusted-root document... }'''
```

The table supplies the root, which a keyless signer needs and a key signer does
not. `config` reaches ocx by path, not as a copy, so
`trusted_root = "trusted-root.json"` resolves against the directory of that
config file, and Bazel watches only the config file: an edit to a root kept
beside it does not refetch. The same holds for any file a watched config file
points at, whichever tier names it: the path form of `extra_ca_certs` and the
`key` file of a `[[trust.policy]]` signer. Use the inline forms
`trusted_root_json`, `extra_ca_certs_pem` and `key_pem`, so that one watched
file carries the document. A table the system config locks wins over `config`.

**Managed config in CI**: a `[managed]` source that is required (the default)
exits **78 on every ocx command** while no snapshot is synced. A fetch's scratch
`$OCX_HOME` holds none, so unless `no_config` is set the repository rules run
`ocx config update` in that scratch home before each ocx run that loads
configuration; a managed source supplied through `OCX_MANAGED_CONFIG` or a
`[managed]` seed is synced there. The rules never run `ocx config setup`, and
the client's own home is never read. A failed sync fails the fetch with a hint
naming `OCX_MANAGED_CONFIG`, and `no_config = True` or `OCX_NO_CONFIG=1` opts
the build out of the tier.

## Reproducibility

Guide: <https://ocx.sh/integrations/bazel/guides/ci-reproducible/>.

- **Project tier** is fully pinned by your committed `ocx.lock` (per-platform
  sha256 digests). A stale lock fails the fetch with exit 65 and names
  `ocx lock`. Nothing is written to your checkout.
- **Package tier**, pick one:
  - `index = "//:index"` freezes tags. Commit an index snapshot
    (`ocx --index index index update ocx.sh/jqlang/jq`) and tags resolve from
    it until you refresh it.
  - A digest in the identifier (`ocx.sh/jqlang/jq:latest@sha256:...`) pins the
    package. The extension records a fact for it, and the repositories it
    produces are reproducible.
  - Neither: a floating tag resolves once, and the extension records the
    platform manifest digests in `MODULE.bazel.lock`. A moved tag changes
    nothing until `bazel mod deps --lockfile_mode=update
    --repo_env=RULES_OCX_UPDATE=<hub>`. A `project` or `index` hub updates its
    own files with `bazel run @<hub>//:update`. See
    [Update locked tools](docs/guides/update-locks.md).
- Commit `MODULE.bazel.lock`, so that a fresh checkout reads the facts and runs
  no `ocx` before a set is fetched.

## Remote execution and caching

Guide: <https://ocx.sh/integrations/bazel/guides/remote-cache/>.

Remote execution is supported. Bazel uploads a set as the inputs of every
action that uses one of its tools. The native launcher needs nothing else on
the executor.

- Only trusted CI lanes write a shared remote repository contents cache. Each
  set is fetched into a scratch `OCX_HOME` from digest-verified blobs, and the
  home of the machine is never read.
- Empty directories of a package are not visible to actions on a remote
  executor.
- A Windows set cannot carry symlinks, because Bazel declares none there. A
  Windows set whose manifest lists a link fails and names the package.
- A set repository keeps no layer cache between fetches. Give the tag
  `blob_dirs`, directories of pre-fetched blobs, when a fetch must run offline.

## API docs

Read the tutorial, guides and API reference at <https://ocx.sh/integrations/bazel/>.
Stardoc generates the API pages into [`docs/`](docs/). Regenerate them with
`bazel run //docs:update`. The site builds from `docs/` with `task site:build`.

## Documentation

- [Tutorial](https://ocx.sh/integrations/bazel/tutorial/): run `shellcheck` in a Bazel test without installing it
- [Share one toolchain](https://ocx.sh/integrations/bazel/guides/pin-toolchain/) between Bazel and developers
- [Environment variables](https://ocx.sh/integrations/bazel/reference/environment/) that reach the repository rules

## Examples

- [`examples/project`](examples/project): workspace toolchain from ocx.toml/lock, and a repository rule that runs a tool of a set
- [`examples/package`](examples/package): ad-hoc packages: floating, frozen-index and digest-pinned
- [`examples/cross_platform`](examples/cross_platform): one package for five platforms, launcher and ABI checks

## License

Apache-2.0. See [LICENSE](LICENSE).
