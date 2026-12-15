# Release procedure

1. `task verify` green locally; CI green on main.
2. `git-cliff --bump` decides the next version (Conventional Commits;
   pre-1.0: feat bumps minor, breaking does NOT bump major).
3. Update `version` in MODULE.bazel and the README Quick start `bazel_dep`
   to match, commit `chore(release): vX.Y.Z`.
4. Tag `vX.Y.Z`, push tag. `release.yml` builds the BCR-compatible source
   archive (git archive, stable tar flags), computes the integrity hash,
   generates notes with git-cliff, publishes the GitHub release.
5. A tag without a prerelease suffix (no `-` in the name) also runs
   `publish-to-bcr` in `release.yml`, which calls `publish.yaml`: it submits the
   version to the Bazel Central Registry from the templates in `.bcr/`, using
   the `BCR_PUBLISH_TOKEN` secret. A submission that needs reopening runs
   `publish.yaml` by hand (`workflow_dispatch`, input `tag_name`).
