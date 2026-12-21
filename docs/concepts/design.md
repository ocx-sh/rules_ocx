<!-- doc_type: explanation -->
<!-- doc_tier: everyday -->
# The vendor model

rules_ocx builds every tool from the output of `ocx vendor`.
This page states the model as a whole: what the rules read, what a tool set is, where facts live, what the launcher does and why actions need no network.

## The manifest contract

`ocx vendor` writes a directory for one platform: the package files, one launcher per tool and a `manifest.json`.
The manifest is the `ocx inspect` report for the selection plus a `schema_version` and a `vendor` object that says what was written to disk. rules_ocx reads version 1.
It is the one `ocx` document the rules parse.
The rules read what the manifest lists (packages, tools, the launchers and symlinks written, and the platform) and nothing else about the store or the registry.
The manifest holds no list of files: the set repository finds them by walking `l/` and `p/`, and runs `ocx vendor` with `--symlink-mode skip --hardlink-mode copy`, so a set holds real files only and the symlinks are declared back from `vendor.packages[].symlinks`.
A manifest with another schema version fails the fetch and names the version it carries.
`ocx vendor` writes no patch companions unless asked: with `patches` on, the rules bake the patches that `ocx exec` would apply into the tree, and they sync a managed config first (see [The config chain](config-chain.md#patches)).

## Tool sets

A tool set is what one `ocx.project` or `ocx.package` tag provides.
Each tag needs `platforms`, the full platform strings the build may run on.
The tag declares one hub repository under its name and one set repository per platform.
The set repository runs `ocx vendor` for its platform and generates its `BUILD.bazel` from the manifest.
The hub holds one toolchain per platform and one `ocx_tool` target per tool.
Bazel selects the toolchain of the platform an action runs on, so a build fetches only that platform's set repository.

A tool is reached by its hub label only, such as `@tools//:jq`.
rules_ocx generates no `alias` target per tool.
The name `update` is reserved: a `project` or `index` hub's `update` target is a configured `ocx`, and a tool of that name is refused.
See [Update locked tools](../guides/update-locks.md).

## Facts

Before it declares the repositories, the extension needs to know which tools exist on which platform.
It runs `ocx vendor --manifest-only` once per listed platform and stores the answer as a fact in `MODULE.bazel.lock`.
A fact is a hit only when everything that decided it still matches: the text of `ocx.lock`, or the package identifier, with the platforms and groups.
While the fact is current, the extension runs no `ocx` and makes no request.
Commit `MODULE.bazel.lock` so that a fresh checkout reads the facts.

Every set repository checks its own manifest against the fact.
A difference fails the fetch and names `bazel mod deps --lockfile_mode=update`, which recomputes the facts.

What a fact holds depends on the declaration kind.
A project stores the text of `ocx.lock`, an index a hash of every file of its snapshot directory, and a tag one platform manifest digest per platform.
Changing one file of the snapshot makes the next `bazel mod deps` resolve the declaration again.
A platform the package has no build for fails with the text `ocx` prints, which names the platform.
A moved tag changes nothing until an update: see [Update locked tools](../guides/update-locks.md).
A package whose identifier carries no digest resolves once, and the extension records the digests it found.
Pin the digest in the identifier or use an index snapshot: see [Fail CI on a stale lock](../guides/ci-reproducible.md).

## The launcher

The launcher of a tool is a small native program, not a script.
It finds its record file `NAME.launch` beside the path it was started by.
It applies the environment that `.launch` record lists and starts the binary.
It finds its root through the runfiles tree of the action, then through the runfiles manifest.
It exits 78 and names the candidates it rejected when neither gives it a root.

On Windows, Bazel writes only the runfiles manifest by default, so a Windows build needs no `--enable_runfiles`.
On macOS the arm64 launcher carries an ad-hoc signature, which Apple silicon requires to start native code.

## Remote execution

A set is a tree of files.
Bazel uploads it as the inputs of every action that uses one of its tools.
The launcher needs no shell, no `ocx` and no network, so the action runs the same on a remote executor that has none of them.
Inputs are content-addressed, so a tool pinned by digest gives the same action key on every machine and the remote cache hits.
[Build with remote execution and a remote cache](../guides/remote-cache.md) shows what runs where.

## What ocx is for

`ocx` runs when Bazel fetches a repository: once per listed platform of a tag, and only when its fact is missing, to compute that fact, and once per set repository to vendor it.
It also runs when you `bazel run` an [update target](../guides/update-locks.md).
No action runs `ocx`, and a build with the repositories already fetched needs neither the binary nor the network.
The extension downloads the `ocx` release it needs, pinned in the module and checked against its sha256.
That release must be ocx 0.7.0 or newer.

## Related pages

- [How rules_ocx works](how-it-works.md): the fetch steps, what a set contains and what is shared with the shell.
- [Trust and config](trust-and-config.md): who decides what a fetch may accept.
- [The config chain](config-chain.md): the config tiers a fetch reads, patches and managed config.
