# Contributing to Nuvi

Thank you for helping. Small, focused changes are the easiest to accept.

## Report a problem or suggest an idea

[Open an issue](https://github.com/ForLess01/Nuvi_STT/issues/new/choose). For a problem, the
most useful details are the version of Nuvi, the engine, the app you were writing in and the
code that the pill showed, such as `NUVI-O01`. You can also
[read the log](docs/development.md#read-the-log): it never contains what you dictated.

Do not attach recordings, transcriptions or screenshots with private text.

## Change the code

1. For something large, open an issue first, so nobody works on it twice.
2. Fork the repository and create a branch from `main`.
3. Build it as the [development guide](docs/development.md) explains, and before you finish run:

   ```bash
   bun fmt    # writes the format of the project
   bun lint
   bun test   # Swift and scripts
   ```

4. Open a pull request that says what changes for the person who uses Nuvi.

| Before you open it | Why |
| --- | --- |
| A new behavior or a fix has a test | Most of Nuvi can be tested without a microphone or a model |
| Texts of the interface are in English and Spanish, with `tr("…", "…")` | Both languages ship in every version |
| Audio, insertion or hotkey changes were tried in the real app | The tests use simulated devices and fields |
| Commits follow [Conventional Commits](https://www.conventionalcommits.org), such as `fix(audio): …` | The history is used to write the release notes |

By contributing you agree that your work is published under the [MIT License](LICENSE).
