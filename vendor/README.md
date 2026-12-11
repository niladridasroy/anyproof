# Vendored Harper crates

harper-core, harper-brill and harper-pos-utils 3.2.0 from crates.io, Copyright Elijah Potter and the Harper
contributors, licensed under the Apache License, Version 2.0 (`LICENSE-APACHE`). Upstream:
https://github.com/Automattic/harper

They are patched into the build through `[patch.crates-io]` in `core/Cargo.toml`.

## Changes from the published 3.2.0 crates

- harper-core: the `zip` dependency is optional behind a new `weirpack` feature, on by default so Harper's
  default API is unchanged. A new default `neural-chunker` feature; with it off, `Document::parse` uses
  `brill_chunker()`.
- harper-brill, harper-pos-utils: a `neural-chunker` feature gates `burn` and the burn chunker.

`wa_core` enables `neural-chunker` by default. Build it with `--no-default-features` for the variant without `burn`.
