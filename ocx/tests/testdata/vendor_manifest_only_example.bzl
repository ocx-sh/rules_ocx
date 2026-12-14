# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 The OCX Authors

"""A `--manifest-only` vendor manifest (no `vendor` object), whose root resolves through an image index."""

visibility(["//ocx/tests"])

MANIFEST_ONLY = """{
  "schema_version": 1,
  "platform": {
    "architecture": "amd64",
    "os": "linux"
  },
  "packages": [
    {
      "name": "cmake",
      "identifier": "ocx.sh/kitware/cmake:3.31.6",
      "pinned_identifier": "ocx.sh/kitware/cmake:3.31.6@sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988",
      "digest": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988",
      "platform": {
        "architecture": "amd64",
        "os": "linux"
      },
      "metadata": {
        "type": "bundle",
        "version": 1
      },
      "layers": [
        {
          "digest": "sha256:9c8b7a6f5e4d3c2b9c8b7a6f5e4d3c2b9c8b7a6f5e4d3c2b9c8b7a6f5e4d3c2b",
          "media_type": "application/vnd.oci.image.layer.v1.tar+xz"
        }
      ],
      "resolution": {
        "pinned_identifier": "ocx.sh/kitware/cmake:3.31.6@sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988",
        "chain": [
          {
            "digest": "sha256:aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11",
            "role": "image_index",
            "media_type": "application/vnd.oci.image.index.v1+json",
            "size": 412
          },
          {
            "digest": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988",
            "role": "manifest",
            "media_type": "application/vnd.oci.image.manifest.v1+json",
            "size": 733
          },
          {
            "digest": "sha256:bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22",
            "role": "config",
            "media_type": "application/vnd.oci.image.config.v1+json",
            "size": 91
          }
        ]
      },
      "closure": {
        "deps": [],
        "surface": {
          "interface": {
            "binaries": [
              {
                "name": "cmake",
                "package": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
              },
              {
                "name": "ctest",
                "package": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
              }
            ],
            "entrypoints": [
              {
                "name": "cmake-gui",
                "package": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
              }
            ],
            "env": [
              {
                "key": "CMAKE_ROOT",
                "kind": "constant",
                "package": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988",
                "value": "${installPath}/share/cmake-3.31"
              }
            ],
            "integrations": [],
            "binaries_complete": true
          },
          "private": {
            "binaries": [
              {
                "name": "cmake",
                "package": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
              },
              {
                "name": "ctest",
                "package": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
              }
            ],
            "entrypoints": [
              {
                "name": "cmake-gui",
                "package": "sha256:1f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a79881f2e3d4c5b6a7988"
              }
            ],
            "env": [],
            "integrations": [],
            "binaries_complete": true
          }
        },
        "conflicts": {
          "entrypoints": [],
          "repositories": []
        }
      }
    }
  ],
  "env": [
    {
      "key": "CMAKE_ROOT",
      "value": "p/1f2e3d4c5b6a7988/c/share/cmake-3.31",
      "kind": "constant"
    }
  ]
}
"""
