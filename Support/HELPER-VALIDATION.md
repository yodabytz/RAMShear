# RAMShear 2.7 helper validation

Source was backed up before modifications to
`backups/RAMShear-before-helper-2026-12-07` (52 original files).

## Environment and scope

- Build host: Intel macOS 12.7.6, Xcode 14.2 / Swift 5.7.2, macOS SDK 13.1.
- Tests on this host: 90 passed, zero failures.
- Universal packaged app and embedded helper: Intel x86_64 and Apple Silicon arm64.
- Separate macOS 13 minimum-target compilation: both app and helper compile for
  both architectures. `vtool -show-build` confirms `minos 13.0`, `sdk 13.1`.
- No macOS 13+ runtime or Apple Silicon hardware is available in this environment.
  Those runtime checks have **not** been performed.
- `security find-identity -v -p codesigning` reports zero valid identities.
  The local bundle is ad-hoc signed; root installation and actual privileged purge
  execution cannot be validated here. This is an explicit build limitation, not
  an authorization failure hidden as a successful clean.

## Reproduction

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" \
swift test --cache-path .build/cache --config-path .build/config \
  --security-path .build/security --disable-sandbox -j 4
python3 scripts/build-app.py --universal --disable-swiftpm-sandbox
codesign --verify --deep --strict build/RAMShear.app
```

macOS 13 compile validation used an isolated source copy at
`/private/tmp/RAMShear-macos13-validation` with only the Package.swift platform
changed from `.v12` to `.v13`. Both architectures were compiled in release mode,
using `.build/macos13-validation` as the build directory. The production bundle
retains Monterey compatibility.

Logs:

- `build/helper-test-results.txt`
- `build/helper-package-results.txt`
- `build/macos13-compile-results.txt`
- `build/helper-bundle-validation.txt`

The first compile found an optional `UnsafeRawPointer` at the XPC data encoder;
it was corrected with a checked unwrap. Final compiles have no errors. The SDK
warns that `SMJobRemove` is deprecated. The isolated compile command also warns
that SwiftPM's `--build-path` spelling is deprecated (`--scratch-path` replaces it).

## Automated coverage

Native Mach readings and memory accounting invariants, real 16 MiB volatile-memory
reclamation, richer VM counters, automatic threshold/pressure/unknown-pressure
checks, the legacy threshold-only migration, sustained conditions, startup and
wake safeguards, stale sample rejection, cooldowns, concurrent request suppression,
automatic failure handling, and monitoring start/stop/restart are covered.

Subprocess tests execute benign `true`, `false`, and a temporary sleeping fixture;
they verify real exit codes 0/1, launch errors without fabricated codes, timeout
termination, and result serialization. They never run root purge or show an
administrator dialog. Existing audit-token/code-signature tests remain in place.

The packaged helper embeds its information/signing policy and launchd plist in
Mach-O sections. Release builds pin the app and helper identifiers to the provided
Developer ID team; ad-hoc builds disable privileged installation. XPC validates
both directions. Commands, paths, arguments, and passwords are never supplied by
the requesting app. Only the two Apple-owned purge paths are eligible.

## Required runtime validation on a signed macOS 13+ Mac

1. Build with `--identity 'Developer ID Application: …' --team-id TEAMID` and
   optionally `--universal`. Install the resulting app in Applications.
2. Open Settings → Helper → Authorize Helper. Verify the native macOS dialog,
   cancellation/error behavior, and subsequent successful helper readiness.
3. Perform a manual clean and inspect the graph, actual purge status/path and
   before/after memory readings in Settings → Diagnostics. Repeat after app
   relaunch to verify authorization persists without repeated prompts.
4. Observe automatic cleanup under an actual sustained warning/critical pressure
   condition with low available memory; confirm no automatic clean at normal or
   unknown pressure, while cooling down, or during another clean. Do not create
   hazardous system pressure solely for testing.
5. Revoke Privileged Access. Verify the launchd job is removed, the app marks the
   helper unavailable, and it cannot launch unattended again without authorization.
6. Repeat on Intel and Apple Silicon, including sleep/wake and light/dark UI.

The service may retain its inert root-owned executable after launchd job removal.
The app does not use AppleScript or attempt to delete protected files itself.

Apple references: [SMJobBless](https://developer.apple.com/documentation/servicemanagement/smjobbless(_:_:_:_:))
and [AuthorizationCopyRights](https://developer.apple.com/documentation/security/authorizationcopyrights(_:_:_:_:_:)).
SMJobBless was chosen for the explicit Authorization Services requirement and
Monterey compatibility; Apple recommends SMAppService for a future modern-only
registration flow.
