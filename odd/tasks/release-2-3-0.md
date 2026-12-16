# Nuvi 2.3.0 (build 9) release
Publish the verified post-2.2.3 hardening and PTT latency / smooth ducking / pre-warm / custom canvas insertion improvements as `v2.3.0` (build `9`) and update `ForLess01/homebrew-tap`.
Branch: `main` (explicit single-branch workflow). Strategy: coherent work-unit commits on `main`, single release `v2.3.0`, version/hash-only tap update.

## Specs

- S1: User explicitly requested pushing `main`, publishing the new release (`2.3.0` build `9`), and updating `ForLess01/homebrew-tap` (`Casks/nuvi.rb`) without overwriting `v2.2.3` or touching the installed `/Applications/Nuvi.app` or rollback backups.
- S2: Preserve conventional Git identity (`Rendo`), existing Apple Development signing identity (`45CA1491D25AD6EC62C137B05AB1FFE63800DCFF`, Team `A2B56D7U5G`), no AI attribution, no notarization claim, and no trust/quarantine/TCC changes.
- S3: Verify full deterministic Swift test suite, distribution script tests, fresh `2.3.0` (build `9`) release build, strict `verify-app.sh` check, `ditto` archive packaging, round-trip extraction + signature verification, published GitHub asset bytes readback, and Homebrew cask Ruby + readback validation.

## Tasks

- T1 [S1,S2]: Coherent work-unit commits on `main` (`a808757`, `f2fee6d`, `30c64d6`, `63f610f`, `2d6631e`, `b57fe08`) — complete.
- T2 [S1,S2]: Release metadata (`Resources/Info.plist` `2.3.0` build `9`), `README.md`, `docs/releases/v2.3.0.md`, and release log — complete.
- T3 [S2,S3]: Fresh release build, strict `verify-app.sh --identity ... --version 2.3.0 --build 9`, package `build/releases/2.3.0/Nuvi.zip`, and round-trip extraction check — complete (PASS).
- T4 [S1,S3]: Push `main` + annotated tag `v2.3.0`, publish GitHub release `v2.3.0` with `Nuvi.zip`, verify remote downloaded bytes — complete (release ID `484572400`, asset ID `889782270`).
- T5 [S1,S3]: Update `version` and `sha256` only in `ForLess01/homebrew-tap` (`Casks/nuvi.rb`), validate Ruby/cask syntax, push `main`, and verify GitHub readback — complete (`a82993b`).

## Log

- L1: Pre-release candidate from identical source code (`b57fe08`, tagged `2.2.3` build `8` locally) passed 366 Swift tests (363 PASS, 3 opt-in probes SKIP, 0 failures), 21/21 `Tests/ScriptTests` PASS, zero-warning release build, verified local install (`/Applications/Nuvi.app`, SHA-256 `0d76eab6a12464fbaf0051b429509f446b833f0f537397624457f866bed9d8fc`), live background Parakeet ANE pre-warm (`04:47:57 -> 04:48:16`), and user physical acceptance.
- L2: Preflight verified `origin/main` at `be8a91e`, no existing `v2.3.0` tag, active `gh` session (`ForLess01`), and `ForLess01/homebrew-tap` currently at `2.2.3` (`1a60ccec82f29bd5d25522a8379491e5075a11ddd6575cdb6c1b1cc85e94abb5`).
- L3: Fresh signed release build (`f851048`) passed `verify-app.sh` (`Identity=45CA1491D25AD6EC62C137B05AB1FFE63800DCFF`, `Version=2.3.0`, `Build=9`, `arm64`, hardened runtime, exact `com.apple.security.device.audio-input` entitlement). Packaged `build/releases/2.3.0/Nuvi.zip` (`4,975,253 bytes`, SHA-256 `da4a334aff605a33dbb51a1a51737aaebef97bb1735116a36d3833945fc93506`; executable SHA-256 `38fa633e54c09c70e2328e2b774502b37d04e9147de505932331f81ca5266959`) and verified round-trip `ditto` extraction with `--compare build/Nuvi.app`.
- L4: Atomic push of `main` (`f851048`) and annotated tag `v2.3.0`. Draft release created, downloaded and verified (`4,975,253 bytes`, exact SHA-256), published as Latest (`https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.3.0`, release ID `484572400`, asset ID `889782270`), and anonymous public download URL verified byte-for-byte.
- L5: Fresh clone of `ForLess01/homebrew-tap` updated `version` (`2.3.0`) and `sha256` (`da4a334aff605a33dbb51a1a51737aaebef97bb1735116a36d3833945fc93506`) only. Validated via `ruby -c` and Homebrew `Cask::CaskLoader::FromContentLoader` (without installation/postflight). Pushed commit `a82993b23ae3fc904cc74a0c2551c747c6fbc35b` to `ForLess01/homebrew-tap` `main`; GitHub readback SHA-256 `e25a3b52646aba95b2df3614148513270e177a40df5a0df8e928019cceb7db84` matched byte-for-byte.

