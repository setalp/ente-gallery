# Gallery Rust workspace

This workspace retains the Photos Flutter bridge, its transitive libraries and
the binding generator. CLI, Ensu, web, desktop and native Apple app bindings are
removed. The shared Flutter bridge exposes only the local lock policy.

From this directory:

```sh
cargo metadata --locked --no-deps --format-version 1
cargo codegen frb photos
cargo test --locked -p ente-assets
cargo test --locked -p ente-ml --features ml-assets --test ml_indexing
```

Code generation only targets the gallery. It does not generate iOS notification,
Auth/Locker, UniFFI or desktop bindings. Flutter, Dart and cargo-expand must be
available as described in [the Android build notes](../docs/local-gallery-build.md).
ML test fixture URLs and checksums live in `crates/ml/tests/fixtures/assets.json`.
The tests download public fixtures/models and then execute the local ML pipeline.

Museum/server integration tests were removed with the server product. Local
library and HTTP asset-transfer tests remain. See `AGENTS.md` for contribution
and end-to-end testing requirements.
