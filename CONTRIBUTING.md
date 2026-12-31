# Contributing to Ente Gallery

Use the toolchain and verification steps in [the build notes](docs/local-gallery-build.md).
Work must preserve on-device storage and explicit consent for optional downloads.
Run relevant Flutter tests and Dart analysis, validate Rust changes as described
in [rust/AGENTS.md](rust/AGENTS.md), and build the gallery Android flavor.

Changes to privacy boundaries need behavioral tests and device traffic checks.
Include the tests run and any remaining validation gaps in pull requests.
Keep upstream copyright notices and AGPL licensing intact.
