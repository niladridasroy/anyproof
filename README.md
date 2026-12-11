<p align="center">
  <img src="brand/png/readme-logo.png" alt="AnyProof" width="400">
</p>

AnyProof is a free, open-source writing assistant for macOS. It checks your writing as you type in the apps
you already use, with the AI model you choose: Claude with your own key, any OpenAI-compatible server
(Ollama, LM Studio, vLLM, RunPod, OpenRouter, OpenAI), or Apple's on-device model.

AnyProof is in development and has no release yet.

## Features

- **Underlines as you type.** Red underlines for mistakes and blue ones for improvements in Slack, mail,
  browsers and other apps. Click an underline to see the fix and accept it.
- **Grammar without AI.** The [Harper](https://github.com/Automattic/harper) grammar and spelling checker runs
  on your Mac, so basic checking needs no network and no model.
- **Your own model.** Pick Claude, any OpenAI-compatible server by its address, or Apple's on-device model.
- **Guarded AI edits.** A rewrite that changes names, numbers, your spelling variant or the meaning of a
  sentence is dropped before you see it. A fix is written only after AnyProof checks that the text box still
  holds exactly what was checked.
- **Your English.** American, British, Canadian, Australian or Indian English, taken from your Mac's
  settings and changeable in setup.
- **Tones and your own words.** Four built-in tones for improvements, plus your own, and a personal
  dictionary that both the grammar checker and the AI respect.

AnyProof does not check terminals, code editors or password fields.

## Privacy

- There is no AnyProof account or server.
- Text you type is held in memory only. It is never logged or written to disk.
- Grammar checking runs on your Mac. Text is sent only to the model you pick, and only sentences from the
  text box you are typing in. With Apple's model or a server on your own Mac, nothing leaves your Mac.
- Plain `http` addresses are accepted only on your Mac or your local network; anything else must use `https`.
- API keys are kept in your login Keychain, on this Mac only.
- AnyProof stores its settings, your tones and dictionary, and daily counts of accepted and dismissed
  suggestions (numbers only) in `~/Library/Application Support/AnyProof`.

## Building

Requirements: macOS 14 or later on Apple Silicon, Xcode 26 or later (for the Foundation Models SDK), and a Rust toolchain
([rustup](https://rustup.rs)).

```bash
zsh scripts/build.sh
```

The app is written to `build/AnyProof.app`. It is signed ad hoc unless `ANYPROOF_SIGN` names a signing
identity. macOS ties the Accessibility permission to the signature, so an ad hoc build has to be turned on
again under Privacy & Security > Accessibility after each rebuild.

For a signed and notarized `build/AnyProof.dmg`, with a Developer ID Application certificate in the keychain
and notary credentials saved under the profile name `anyproof`:

```bash
zsh scripts/release.sh
```

Tests:

```bash
swift test
```

```bash
cd core && cargo test
```

## Layout

- `core/`: the Rust checking core (`wa_core`): Harper behind a UTF-16 contract, the AI session, and the
  guards on AI rewrites, exported to Swift through UniFFI.
- `Sources/AnyProofKit/`: accessibility, underline drawing, guarded replacement and the model providers.
- `Sources/AnyProofCore/`: the app: menu bar, setup window and the assistant for the focused text box.
- `Sources/AnyProof/`: the launcher inside the app bundle.
- `vendor/`: patched Harper crates (see `vendor/README.md`).
- `brand/`: logo and icon sources.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Contributions require agreeing to the
[Contributor License Agreement](CLA.md).

## License

Copyright (C) 2026 Niladri Das Roy.

AnyProof is licensed under the [GNU General Public License v3.0 only](LICENSE). The vendored Harper crates are
licensed under the Apache License 2.0; see [NOTICE](NOTICE).
