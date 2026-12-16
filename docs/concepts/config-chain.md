<!-- doc_type: explanation -->
<!-- doc_tier: integration -->
# The config chain

OCX reads its configuration from a chain of files, and a fetch runs inside that chain.
This page names the tiers, says what Bazel watches, and lists what stays outside the watch.
For what a fetch verifies, see [Trust and config](trust-and-config.md).

## The config chain

OCX loads these files, lowest precedence first: the system file, the user file, `$OCX_HOME/config.toml`, the managed-config snapshot, each file of `OCX_CONFIG` and `--config`.
rules_ocx passes no `--config`.

| Tier | Linux | macOS | Windows |
| --- | --- | --- | --- |
| System | `/etc/ocx/config.toml` | `/etc/ocx/config.toml` | `%ProgramFiles%\ocx\config.toml`, or `C:\Program Files` when `ProgramFiles` is unset, empty or POSIX-absolute |
| User | `$XDG_CONFIG_HOME/ocx/config.toml` when absolute, else `~/.config/ocx/config.toml` | `~/Library/Application Support/ocx/config.toml` | `%APPDATA%\ocx\config.toml` |

Every `ocx` run of the extension and the repository rules has a fresh scratch `OCX_HOME`, so the `$OCX_HOME` tiers of your machine do not apply.
Whatever mirrors and registries your system and user config declare apply to the fetch.
The update targets run in your own `OCX_HOME` and read its tiers.

Bazel can only invalidate on inputs it knows, so a set repository watches the system file, the user file and every file of an ambient `OCX_CONFIG`, including paths that do not exist yet.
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
`no_config` sets `OCX_NO_CONFIG=1`: OCX drops the user, `$OCX_HOME` and managed tiers.
A `[[trust.policy]]` or `signatures` setting in those tiers goes with them.
It still loads the system file and keeps only the sections that file locks, such as mirrors, registries, trust policy, Sigstore tables and the extra CA pair.
The `config` file stays, and `no_config` also blanks an ambient `OCX_CONFIG`.

`no_config` does not switch verification off.
The default `signatures` rule, the system locks and the `config` file still apply.
A build that relies on a policy therefore puts it in the `config` file.
Under `no_config` (the attribute, or an ambient `OCX_NO_CONFIG`) the user file is not watched and the system file still is.

## Patches

A patch never reaches a vendored set.
`ocx vendor` writes no patch companions, so a `[patches]` section in a config changes nothing in a set.

## Managed config in CI

A required `[managed]` source with no synced snapshot exits 78 on every ocx command.
The scratch `OCX_HOME` of a fetch holds no snapshot.
The repository rules never run `ocx config setup` or `ocx config update`, because adopting a managed config is an explicit human step.
The failure message names the command to run.
`no_config = True` opts the build out of the tier.

## What the watch does not cover

- A file that a watched config file points at is not watched, whichever tier names it. That covers the `trusted_root` of a `[sigstore]` table, the path form of `extra_ca_certs` and the `key` file of a `[[trust.policy]]` signer. Only the config file itself is. Use the inline forms `trusted_root_json`, `extra_ca_certs_pem` and `key_pem`, so that an edit changes the watched file.
- The update targets run outside Bazel and watch nothing.
