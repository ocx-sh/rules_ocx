<!-- doc_type: explanation -->
<!-- doc_tier: integration -->
# Trust and config

A fetch runs inside OCX's configuration chain rather than around it.
This page explains who can change what a fetch accepts, and which knobs close those paths.
The tiers of the chain, patches and managed config are on [The config chain](config-chain.md).

## The posture tag

`ocx.policy` loosens verification, and it only ever loosens.
It cannot enable verification.
What a fetch verifies depends on the declaration kind and the config, as [What a fetch verifies](#what-a-fetch-verifies) shows.

```starlark
ocx.policy(
    allow_unverified = True,       # OCX_NO_VERIFY=1 on every ocx call
    allow_yanked = True,           # OCX_ALLOW_YANKED=1
)
```

With no tag, nothing is loosened.
The tag is root-module only and at most one may exist.
The same two attributes sit on the public `ocx_set_repo` rule, so a module that declares it directly sets its own posture.

### What `allow_unverified` turns off

`allow_unverified` writes `OCX_NO_VERIFY=1` on every `ocx` call of the build.
It applies to every registry of the build, and it turns off three things:

- The signature check of every package, against the publishers an index lists and against every `[[trust.policy]]`.
- Every refusal that check raises, such as a publisher mismatch, or `signatures = "required"` when no system config locks it.
- The signature check of the index catalog, including the refusal of `index_signature = "enforce"`.

One setting stops it.
A system config that sets `signatures = "required"` for a registry makes `ocx` refuse `OCX_NO_VERIFY` for that registry, with exit 81 (`no_verify_refused`).
Only the value `required` counts, and only from the system config, where `ocx` locks it.
The same value in a user config, in `$OCX_HOME` or in a file of `OCX_CONFIG` is not locked, and `allow_unverified` overrides it.
A locked `[[trust.policy]]` and a locked `index_signature` do not stop it either.

## What a fetch verifies

`ocx` verifies a package in a fetch under two rules, and both come from its config chain and its index.

- A `[[trust.policy]]` whose `scope` covers the package. A signature must match one of its signers.
- The publishers that the index lists for the package. The `signatures` setting of the registry governs this rule: `if_declared` (the default) checks a package that lists publishers, `required` refuses one that lists none, and `off` skips the check.

The second rule needs a committed copy of the package root, because a request that names a digest reads publishers from the committed root alone.
Every fetch runs in a scratch `OCX_HOME` that holds none, so the declaration kinds differ:

| Declaration | Publishers the fetch reads | Default `if_declared` | `signatures = "required"` |
| --- | --- | --- | --- |
| `project` | None: the lock names digests. | Unverified. | Every package is refused with exit 81. |
| `package` with a digest | None. | Unverified. | Refused with exit 81. |
| `package` with a tag | The root the extension reads when it resolves the tag. The set fetch names the digest and reads none. | The resolve checks a package that lists publishers. The set fetch does not. | The set fetch is refused with exit 81. |
| `package` with `index` | The roots committed in the snapshot. | Checks a package whose snapshot root lists publishers. | Refuses a package whose snapshot root lists none, with exit 81. |

A `[[trust.policy]]` is the one rule that verifies every kind, because it needs no root.
Put it in the file that the `config` attribute names, and set `no_config = True` so that no user or home config supplies a policy beside it:

```toml
# ocx-config.toml, named by config = "//:ocx-config.toml"
[[trust.policy]]
scope = "ocx.sh/acme/*"
signers = [{ kind = "key", key_pem = "-----BEGIN PUBLIC KEY-----\n...\n-----END PUBLIC KEY-----\n" }]
```

A package inside the scope fails the fetch without a matching signature.
The exit is 79 for no signature and 65 for one that the key does not verify.
A keyless signer also needs a pinned root: see [Pinning a Sigstore trusted root](#pinning-a-sigstore-trusted-root).
`ocx lock` checks the publishers that a tag resolves against when it writes the lock.
A project therefore checks them on the machine that locks, not when it vendors.

## Why two environment variables never pass through

`OCX_NO_VERIFY` and `OCX_ALLOW_YANKED` are never read from the environment.
rules_ocx writes them on every invocation, so an exported value cannot switch verification off.
An exported `OCX_ALLOW_YANKED` has no effect.
Ask for yanked releases with `ocx.policy(allow_yanked = True)`.

`OCX_MIRRORS`, `OCX_INSECURE_REGISTRIES` and `OCX_EXTRA_CA_CERTS` are different: they are site-authoritative and redirect or weaken the transport.

Variables that no table lists reach `ocx` too, because it inherits the environment of the Bazel process.
`HTTPS_PROXY`, `HTTP_PROXY`, `ALL_PROXY`, `NO_PROXY` and their lower-case spellings change the route of a fetch.
On Linux, `SSL_CERT_FILE` and `SSL_CERT_DIR` change which host trust store `ocx` reads.
A change to one does not refetch, because Bazel does not know it.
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
A keyless signer needs it, whether a `[[trust.policy]]` or the publishers of an index name that signer.
A key signer does not.
[What a fetch verifies](#what-a-fetch-verifies) says which fetches verify at all.

`config` reaches OCX by path, not as a copy.
A relative `trusted_root = "trusted-root.json"` therefore resolves against the directory of that config file.
Bazel watches only the config file, so an edit to a root kept beside it does not refetch.
`trusted_root_json` inlines the document, so the one watched file carries it.

An ambient `OCX_CONFIG` or a user config can carry such a table too.
`no_config = True` with a `config` that carries it closes that path.
A table the system config locks wins over `config`.
