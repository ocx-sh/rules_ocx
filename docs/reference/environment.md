<!-- doc_type: reference -->
# Environment variables

The environment variables that reach the rules_ocx repository rules, and the ones that do not.
Every `OCX_*` variable the rules pass to `ocx` belongs to one of four classes: site, translucent, explicit or pinned.

## Local ocx binary

| Variable | Effect |
| --- | --- |
| `OCX_INSTALL_BINARY` | Absolute path of an `ocx` binary to use instead of the release. Needs `OCX_INSTALL_BINARY_SHA256`. The binary must be ocx 0.7.0 or newer ([what ocx is for](../concepts/design.md#what-ocx-is-for)). |
| `OCX_INSTALL_BINARY_SHA256` | Digest of that file, 64 lowercase hex characters. A wrong digest fails the fetch, and a later edit of the file changes nothing. |

Pass both with `--repo_env` and add `--lockfile_mode=off`, because the pair is not part of the lock file.

## Mirror of the ocx release

| Variable | Effect |
| --- | --- |
| `OCX_INSTALL_DIST_URL` | Fetch the release manifest from a mirror. A manifest named `<sha256>.json` is verified, any other name is fetched unverified. |
| `OCX_INSTALL_MIRROR_URL` | Rewrite the `ocx` binary download to `<mirror>/<tag>/<filename>`. The sha256 is enforced either way. |

## Site: forwarded unchanged

The repository rules read these eleven variables from the environment of the Bazel client and pass each one to `ocx`.

| Variable | Effect |
| --- | --- |
| `OCX_MIRRORS` | JSON map from registry host to mirror URL. Lock file digests stay keyed to the upstream host. |
| `OCX_INSECURE_REGISTRIES` | Comma list of registries allowed over plain HTTP. |
| `OCX_EXTRA_CA_CERTS` | Extra TLS roots, for example a corporate proxy CA. |
| `OCX_OFFLINE` | Disables network access. |
| `OCX_FROZEN` | A tag missing from the local index errors instead of being fetched. |
| `OCX_REMOTE` | Use the remote index by default. |
| `OCX_JOBS` | Maximum number of packages pulled in parallel. |
| `OCX_INDEX` | Path of the local index directory. |
| `OCX_DEFAULT_REGISTRY` | The registry a bare identifier resolves under. |
| `OCX_MANAGED_CONFIG` | OCI reference that overrides the `[managed]` source. The rules sync it with `ocx config update` unless `no_config` is set. |
| `OCX_VENDOR_PATCHES` | Boolean. Bake patches into a vendored set. The `patches` attribute of the tag wins over it, and a changed value fetches the set again ([patches](../concepts/config-chain.md#patches)). |

`OCX_MIRRORS`, `OCX_INSECURE_REGISTRIES` and `OCX_EXTRA_CA_CERTS` can weaken transport.

Variables that no table lists do the same, because `ocx` inherits the environment of the Bazel process.
`HTTPS_PROXY`, `HTTP_PROXY`, `ALL_PROXY`, `NO_PROXY` and their lower-case spellings change the route of a fetch.
On Linux, `SSL_CERT_FILE` and `SSL_CERT_DIR` change which host trust store `ocx` reads.
A change to one does not refetch, because Bazel does not know it.
Pin digests with `ocx.lock` or an `@sha256:` reference to close that.

Registry credentials, `OCX_AUTH_<REGISTRY>_{TYPE,USER,TOKEN}`, are not in the table.
The `ocx` runs inherit the process environment, so they reach `ocx` all the same.
Bazel cannot enumerate them, so run `bazel fetch --force` after a change.

## Translucent: ambient unless an attribute overrides

| Variable | Attribute | Effect |
| --- | --- | --- |
| `OCX_CONFIG` | `config` | List of config files, separated like `PATH` (`:` on Unix, `;` on Windows). The attribute replaces an ambient value. |
| `OCX_NO_CONFIG` | `no_config` | Drop the user, `$OCX_HOME` and managed tiers, a policy there included. The system file's locked sections and the `config` file stay. The attribute turns it on, and it blanks an ambient `OCX_CONFIG`. |

Every entry of `OCX_CONFIG` must be an absolute path, and each one is watched.
A relative value is refused, because a repository rule runs from Bazel's own working directory and cannot watch it.

A Sigstore trusted root is not an environment variable of the fetch.
Pin one in a `[sigstore."<fulcio host>"]` table of the file the `config` attribute names, as [Trust and config](../concepts/trust-and-config.md#pinning-a-sigstore-trusted-root) shows.

## Explicit: never read from the environment

| Variable | Why |
| --- | --- |
| `OCX_NO_VERIFY`, `OCX_ALLOW_YANKED` | Written on every call from [`ocx.policy`](../concepts/trust-and-config.md#the-posture-tag), `1` or `0`. An exported value changes nothing. |

## Pinned: a fixed value on every call

| Variable | Value | Why |
| --- | --- | --- |
| `OCX_PROJECT` | empty | Project context comes from the explicit `--project` flag. |
| `OCX_QUIET` | `0` | An ambient value would drop the stdout report. The one report the rules read from stdout is the `ocx version` of a local binary. |
| `OCX_NO_PROJECT` | `1` | A fetch cannot walk directories from Bazel's working directory. |
| `OCX_NO_CONFIG_REFRESH` | `1` | No background managed-config refresh runs inside a fetch. |

## Update targets

The update target of a `project` or `index` hub gets the four pinned variables above, the explicit pair and `OCX_NO_CONSENT=1`, so `ocx` stamps no shell-activation consent for your project.
It also gets `OCX_CONFIG` and `OCX_NO_CONFIG` from the `config` and `no_config` of the declaration.
It runs outside the fetch, in your own environment and `OCX_HOME`: every other variable, the site class included, is whatever your shell holds.
See [Update locked tools](../guides/update-locks.md).

## OCX_HOME

`OCX_HOME` is never forwarded.
Every `ocx` run of the extension and the repository rules gets a fresh scratch `OCX_HOME` inside its own directory. A repository rule deletes it before the run returns.
