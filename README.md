<p align="center">
  <img src="brand/png/readme-logo.png" alt="AnyProof" width="400">
</p>

<p align="center">
  <a href="https://github.com/niladridasroy/anyproof/releases/latest"><img src="https://img.shields.io/github/v/release/niladridasroy/anyproof?label=release&color=4f46e5" alt="Latest release"></a>
  <a href="https://github.com/niladridasroy/anyproof/stargazers"><img src="https://img.shields.io/github/stars/niladridasroy/anyproof?style=flat&color=f59e0b&logo=github" alt="GitHub stars"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20silicon-arm64-black?logo=apple" alt="Apple silicon">
  <img src="https://img.shields.io/badge/AI-bring%20your%20own-0ea5e9" alt="Bring your own AI">
  <img src="https://img.shields.io/badge/notarized-Developer%20ID-16a34a?logo=apple" alt="Notarized by Apple">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 license"></a>
</p>

<p align="center">
  <a href="https://github.com/niladridasroy/anyproof/releases/latest/download/AnyProof.dmg"><img src="https://img.shields.io/badge/Download%20for%20Mac-.dmg-111827?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac (.dmg)"></a>
</p>

<p align="center"><sub>The button starts the download straight away (about 11 MB) · <a href="https://github.com/niladridasroy/anyproof/releases">All releases</a> · <a href="CONTRIBUTING.md">Contribute</a></sub></p>

AnyProof is a free, open-source writing assistant for macOS. It checks your writing as you type in the apps
you already use, with the AI model you choose: Claude with your own key, any OpenAI-compatible server
(Ollama, LM Studio, vLLM, RunPod, OpenRouter, OpenAI), or Apple's on-device model.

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

For debugging, AnyProof can write numbers-only trace files (indicator states, underline placement, failed
Accepts and suggestion timing) to `~/Library/Application Support/AnyProof`. They are off by default and never
hold text. To turn them on, run this and restart AnyProof:

```bash
defaults write io.github.anyproof.AnyProof diagnosticTraces -bool true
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
