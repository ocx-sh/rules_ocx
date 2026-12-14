<!-- doc_type: explanation -->
<!-- doc_tier: integration -->
# Trust and config

A fetch runs inside OCX's configuration chain rather than around it.
This page explains who can change what a fetch accepts, and which knobs close those paths.

## The posture tag

`ocx.policy` loosens verification, and it only ever loosens.
It cannot enable verification, because OCX attaches that only under an operator-configured `[[trust.policy]]`.

```starlark
ocx.policy(
    allow_unverified = True,       # OCX_NO_VERIFY=1 on every ocx call
    allow_yanked = True,           # OCX_ALLOW_YANKED=1
)
```

With no tag, nothing is loosened.
The tag is root-module only and at most one may exist.
The same two attributes sit on the public `ocx_set_repo` rule, so a module that declares it directly sets its own posture.

## Why two environment variables never pass through

`OCX_NO_VERIFY` and `OCX_ALLOW_YANKED` are never read from the environment.
rules_ocx writes them on every invocation, so an exported value cannot switch verification off.
An exported `OCX_ALLOW_YANKED` has no effect.
Ask for yanked releases with `ocx.policy(allow_yanked = True)`.

`OCX_MIRRORS` and `OCX_INSECURE_REGISTRIES` are different: they are site-authoritative and redirect the transport.
Pin digests with `ocx.lock` or an `@sha256:` reference to close that.

## Pinning a Sigstore trusted root

OCX takes the trusted root of a verifying fetch from a `[sigstore."<fulcio host>"]` table in its config tiers.
Every `ocx` run of rules_ocx has a scratch `OCX_HOME`, so the convention file `$OCX_HOME/sigstore/trusted-root.json` never exists.
A build pins the root in the file the `config` attribute names:

```toml
# ocx-config.toml, named by config = "//:ocx-config.toml"
[sigstore."fulcio.sigstore.dev"]   # or your own Fulcio host
trusted_root_json = '''{ ...the trusted-root document... }'''
```

The table supplies the root.
Verification still needs an operator `[[trust.policy]]`.

`config` reaches OCX by path, not as a copy.
A relative `trusted_root = "trusted-root.json"` therefore resolves against the directory of that config file.
Bazel watches only the config file, so an edit to a root kept beside it does not refetch.
`trusted_root_json` inlines the document, so the one watched file carries it.

An ambient `OCX_CONFIG` or a user config can carry such a table too.
`no_config = True` with a `config` that carries it closes that path.
A table the system config locks wins over `config`.

## The config chain

OCX layers system, user, `$OCX_HOME/config.toml`, the managed-config snapshot, `OCX_CONFIG` and `--config`.
Every `ocx` run of rules_ocx has a fresh scratch `OCX_HOME`, so the `$OCX_HOME` tiers of your machine do not apply.
Whatever mirrors and registries your system and user config declare apply to the fetch.

Bazel can only invalidate on inputs it knows, so a set repository watches every discovered config path, including paths that do not exist yet.
Creating a user config file therefore refetches the set repositories.
That is deliberate: a config edit that changes a resolution must not survive as a stale cache entry.
The extension, which computes the facts, watches no ambient config.

To take the host out of the loop, commit a config and ignore the rest.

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

`config` sets `OCX_CONFIG`.
`no_config` sets `OCX_NO_CONFIG=1` and drops the user and managed tiers.
The system config keeps the sections it locks and loses the rest.
`no_config` also blanks an ambient `OCX_CONFIG`.

## Patches

A patch never reaches a vendored set.
The manifest of a set is the same with or without `[patches]` in a config, so the rules model no patch companions and `OCX_PATCHES` and `OCX_PATCH_SNAPSHOT` change nothing in a set.

## Managed config in CI

A required `[managed]` source that was never synced exits 78 on every ocx command.
The repository rules never run `ocx config setup` or `ocx config update`, because adopting a managed config is an explicit human step.
The failure message names the command to run.
`no_config = True` opts the build out of the tier.

## Exceptions to the watching rule

- `/etc/ocx/config.toml` is skipped on Windows, because it is not an absolute Windows path.
- A tag with `no_config = True` watches no discovered tier.
