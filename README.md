# RAMShear

**Trim the excess. Free your memory.**

A local, native SwiftUI menu bar utility for macOS 12 Monterey and newer. No Dock icon, dependencies, accounts, telemetry, or network calls.

## Build and run

Requires Xcode 14.2 or newer, the macOS SDK, and Python 3 for app packaging.

In restricted build environments, pass `--disable-swiftpm-sandbox` to the packaging script if nested SwiftPM build sandboxes are unavailable. Compiler caches stay inside `.build`.

```sh
swift test
python3 scripts/build-app.py
open build/RAMShear.app
```

Open `Package.swift` in Xcode to browse and debug the source. Run the packaged `.app` for login items and notifications; `swift run` is useful only for development. The app embeds a separate privileged purge helper. Native cleaning remains available without authorizing it. The build script does not change login settings.

Artwork lives in `Sources/RAMShear/Resources/app-icon.png` and `statusbar-icon.png`. Packaging derives the macOS `.icns` sizes from that app icon and includes both PNGs inside the signed bundle. The original supplied images at the repository root remain unchanged.

Build a universal app for Intel and Apple Silicon:

```sh
python3 scripts/build-app.py --universal
```

**Native Normal and Extreme Clean require no administrator password. Authorizing the optional system purge helper uses macOS administrator authentication once.** Both discard volatile memory, then use bounded temporary allocations to encourage macOS to reclaim cached pages. Every temporary allocation is released before results are measured.

**Normal** makes one allocation pass up to its starting free RAM. **Extreme** makes up to three adaptive cache passes. A physical-RAM-dependent compressor-growth threshold (up to 512 MB per pass) releases all temporary RAM and allows 350 ms to settle before reassessing. Further passes require observable available-memory gain or cache/discardable reclamation. Extreme permits cumulative compressor growth up to 1/12 of physical RAM (2 GB cap) and new paging up to 1/96 (256 MB cap); Normal retains its 32 MB compression limit and zero paging allowance. Both modes stop for unknown/elevated pressure, their paging/compression limits, the available-memory reserve, or the time limit. Extreme can briefly slow switching back to affected apps. Version 2.7 adds an authorized system-purge step before the existing native engine.

For privileged helper installation and public distribution, sign with your own Developer ID Application certificate and team ID:

```sh
python3 scripts/build-app.py --universal \
  --identity 'Developer ID Application: Your Name (ABCDEFGHIJ)' \
  --team-id ABCDEFGHIJ
```

Move the app to `/Applications` if desired and launch it. For public distribution, notarize and staple the Developer ID signed bundle using your own Apple credentials. Those credentials and signing certificates are not included. Building never installs the privileged helper or invokes administrator authentication.

## Features and behavior

- Supplied ram-head menu bar artwork with live available-memory text enabled by default. The number can be hidden in Settings. The supplied color app icon is used in Finder and the popover; the white status artwork uses macOS template rendering for light/dark appearances.
- Compact popover with installed RAM, available/used memory, cached files, physical compressor footprint, swap used, actual kernel pressure, and a bounded memory-history graph.
- **Memory Grazers** shows the top three apps/background services with icons, names, and readable process-footprint estimates. Child processes and helpers are grouped by identifiable app ancestry or bundle path; shared WebKit services may remain separate. It samples only the current user's readable processes, without elevation, and refreshes every five seconds while the popover is open. Polling stops when it closes. App/process names are not saved in cleaning diagnostics. Details scroll on smaller screens while cleaning controls stay visible.
- Starts monitoring at launch and samples every five seconds on a utility queue, with timer tolerance; 100 history samples, idempotent start/stop, no subprocess polling. Pressure transitions also request a sample. Mach host ports are released after every sample.
- **Normal Clean** calls public Mach `VM_PURGABLE_PURGE_ALL`, then makes one bounded allocation-and-release pass using public `mmap`/`munmap`. It never accesses other applications’ task ports.
- **Extreme Clean** makes up to three adaptive passes and can budget up to an additional 75% of reported file cache, capped at 2 GB extra. Both modes cap temporary memory at 60% of physical RAM and 12 GB, reserve 5% of installed RAM (512 MB minimum, 2 GB maximum) of estimated available memory, and check safety conditions before every 16 MB chunk. Normal has a 10-second limit; Extreme has a 20-second total limit including recovery. Every completed adaptive pass releases its buffers, repeats native volatile-memory reclamation, and checks the recovered state before attempting another pass. “Completed adaptive passes” includes passes released early at the soft threshold; it does not imply that each original allocation budget was exhausted. Guards are observational, not a guarantee that no transient compression can occur.
- During cleaning, the green panel shows actual allocated-byte progress, pass count, Cancel, live free RAM, and elapsed time. Temporary allocations lower free RAM during the pass. Every exit releases them; final results are measured afterward. The optional Apple purge stage exposes no completion percentage and uses indeterminate progress. Stop reasons and before/after results can be copied.
- Automatic cleaning requires **both** a low available-memory threshold and confirmed elevated/critical macOS pressure for 30 seconds. Unknown and normal pressure never qualify, even with legacy threshold-only preferences. Threshold, chosen Normal/Extreme mode, interval, and cooldown remain configurable. Default: below 15% available RAM, one-minute minimum interval, ten-minute cooldown. The longer interval wins. Errors pause automation. Startup, wake, stale readings, concurrency, and cooldown checks remain in place. Under elevated pressure the allocation engine skips creating more pressure; native reclamation and, when authorized, system purge still run.
- Manual cleaning has a 30-second pause after completion with a live countdown. Automatic cleaning still uses its configured interval/cooldown (a two-minute minimum and ten-minute default). No overlapping operations, application termination, or synthetic pressure notifications.
- Notifications are opt-in. Launch at login uses Service Management, including a bundled Monterey login item. Appearance follows the system or can be set to light/dark.

**Compatibility:** macOS 12 Monterey and newer, Intel and Apple Silicon. Only the separate optional system-cache purge needs elevation. Universal builds include both architectures; Apple Silicon runtime validation still requires that hardware.

## Memory accounting

RAMShear records active, inactive, speculative, anonymous, file-backed, purgeable, wired, compressor physical bytes, pre-compression logical bytes, page-in/out, swap-in/out, compression/decompression counters through `host_statistics64`, the native page size (including Apple Silicon), `vm.swapusage`, and memory-pressure dispatch events. It also samples `kern.memorystatus_vm_pressure_level` when available so pressure is populated at launch, before a dispatch transition occurs. If access to swap statistics is denied, the row displays “Unavailable” while other monitoring continues.

“Available” uses installed RAM minus the app, wired, and compressed footprints. App memory is estimated from anonymous pages minus purgeable pages. This uses the public Mach components also used by the installed reference app’s headroom display. Subtraction is bounded and available memory cannot fall below immediately free pages. Cached files remain informational and are not counted again as additional installed RAM. This is a public-counter estimate, not a promise of byte-for-byte equivalence to Activity Monitor's private accounting. When app/wired components are absent in synthetic snapshots, the fallback conservatively estimates free plus the larger of non-speculative file cache and purgeable memory, avoiding overlaps.

After releasing all temporary memory, RAMShear samples immediately and again two seconds later. The primary result uses the change in **available memory**, matching the displayed quantity the user compares with Memory Clean 2. Changes in immediately free pages, cache, compression, app memory, wired memory, and swap remain separate diagnostic readings. A cache-to-free conversion can increase free pages while available memory stays unchanged; this must not be labelled an available-memory gain. These system-wide observations include other apps' activity and do not establish causation or a runtime speed improvement. Swap is measured and never deleted or forced to shrink.

The allocation pass is an independent implementation of a general allocate/write/release approach observed in the locally installed Memory Clean 2 v2.1.2 binary; its stronger cleaning path repeats the pass. RAMShear adds explicit budgets, cancellation, pressure checks, and compression/swap guards. No side-by-side performance parity has been established, including the user’s reported 2.6 GB result. Live nonvolatile application memory cannot be simply discarded. A rising free-memory counter is not proof of faster application performance.

macOS already reclaims memory when necessary. Purging cached files can slow subsequent file access and cannot guarantee improvement. RAMShear prioritizes pressure rather than maximizing unused RAM.

## Authorized system purge helper

The app embeds `Contents/Library/LaunchServices/com.ramshear.helper`. Settings → Helper authorizes it through `AuthorizationCreate`/`AuthorizationCopyRights` and `SMJobBless`; launchd installs and launches the service. macOS presents its native administrator dialog. RAMShear never reads, handles, stores, or logs administrator passwords. No AppleScript, shell commands, setuid executable, or deprecated `AuthorizationExecuteWithPrivileges` is used in the shipped app. Legacy AppleScript code remains isolated in a test-only target.

A Developer ID signed app/helper pair is required for root installation. Ad-hoc development bundles include the helper but fail closed for privileged authorization, with an explanation in Settings. Build with both `--identity` and `--team-id` above. No valid signing identity is installed in the current build environment. Native cleaning remains available in development builds. Building never authorizes or installs a system service.

The embedded app/helper signing requirements pin their identifiers and signing team. Every XPC request/reply is validated using its kernel-provided audit token and code-signing requirement. The helper accepts only `ping` and `clean`; it never accepts commands, executable paths, arguments, or shell text. It tries `/usr/bin/purge`, falling back only to Apple's `/usr/sbin/purge` (the path present on this Monterey machine). It enforces its own concurrency and 30-second minimum attempt interval. The child has a 30-second timeout and bounded termination escalation affecting only that child.

The reply preserves the actual exit status, signal termination, timeout, and selected system path. Launch failures have no invented exit code. Nonzero/signal/timeout results fail the cleaning attempt visibly and are saved in local diagnostics. A successful purge is followed by the native engine and before/after observations; exit status zero does not guarantee an available-memory increase.

After authorization, manual and high-pressure automatic requests reuse the installed service without asking for a password each time. Settings → Helper → Revoke Privileged Access removes the launchd job using Authorization Services and Service Management, disables access from the app, and prevents further unattended service launches. macOS may request administrator authorization for revocation. Service Management can retain the inert root-owned executable after job removal. Authorization rights in the app are destroyed after each installation/removal attempt.

This compatibility implementation uses [Apple's SMJobBless authorization flow](https://developer.apple.com/documentation/servicemanagement/smjobbless(_:_:_:_:)), supporting Monterey as well as newer systems. Apple recommends SMAppService for new macOS 13+ service registration. SMJobRemove is deprecated and produces a compiler warning with this SDK. A future migration should replace installation and revocation together rather than mixing daemon ownership models.

## Validation

`swift test` covers native memory reads, accounting invariants, overlapping memory categories, pressure gating, sustained pressure, thresholds, cooldowns, busy-state suppression, and policy safety floors. Legacy security tests exercise real anonymous XPC requests/replies, reject mismatched signing requirements and fabricated message identities, verify exact-build requirements, check SHA-256 digests, and validate shell/AppleScript escaping and installer syntax without executing privileged installation. The packaging script verifies the complete bundle's code signatures. See [helper validation](Support/HELPER-VALIDATION.md) for the current build results and remaining signed-helper/macOS 13+ runtime checks.


Apple’s [memory guide](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac) describes memory pressure using free memory, swap rate, wired memory, and file cache. Compression alone is not the pressure indicator. RAMShear’s thresholds are bounded implementation choices, not Apple-prescribed performance guarantees.

## Automatic local diagnostics

Every packaged-app cleaning attempt saves its results automatically in `~/Library/Logs/RAMShear/`. `latest-clean.txt` is a readable report; `latest-clean.json` contains structured memory samples, stage timestamps, progress, actual stop reasons, version/OS/architecture, cleaning settings, and allocation timing. Final reports retain the last 20 attempts as `clean-<UUID>.json`. The latest files update during an attempt, so an interrupted run retains its last known state without claiming completion.

Open **Settings → Diagnostics** to read the latest report, open it in a text editor, or reveal the files in Finder. Reports survive restarting the app. Writes run on a utility queue during cleaning; idle monitoring records only automation state/settings transitions, not a continuous sample history. A save error is visible in Diagnostics. Files are local, owner-readable/writable, and contain no passwords, application contents, or process lists. Nothing is sent to any external service automatically.

`latest-automation.json` and `latest-automation.txt` separately record why automatic cleaning is armed, checking a sustained threshold, waiting for selected pressure, cooling down, cleaning, disabled, or unable to read fresh memory. They update only on state/settings transitions and preserve the latest cleaning report. The same live status appears beside the automatic toggle and in Settings. Errors pause automation with a visible reason.

## Real measurements and comparison

`RAMShearBenchmark` records baseline and follow-up free RAM, discardable memory, file cache, compression, swap when permitted, operation latency, OS version, architecture, and user ID. It saves raw JSON locally. Its `normal` and `extreme` modes use the production bounded allocator and skip it if pressure is unknown. `native` tests only volatile-memory reclamation.

```sh
swift run RAMShearBenchmark --mode observe --seconds 15 --output build/benchmark-control.json
swift run RAMShearBenchmark --mode normal --seconds 15 --output build/benchmark-normal.json
swift run RAMShearBenchmark --mode extreme --seconds 15 --output build/benchmark-extreme.json
swift run RAMShearBenchmark --mode external --seconds 30 --output build/benchmark-reference.json
```

For `external`, start the reference cleaner when the harness prints its recording message. Use comparable workloads, repeated trials, and both orders; one live run cannot establish causation or superiority. `observe` makes no cleaning call. `native` performs volatile-memory reclamation only; `normal` and `extreme` exercise the full allocation modes. Missing swap/pressure values are explicit rather than invented. Tests include a small 16 MB volatile cache to prove that the kernel actually discards marked pages without root; that fixture does not constitute a comparison against Memory Clean 2.

See [memory-reclamation research](Support/MEMORY-RECLAMATION-RESEARCH.md) for the screenshot evidence, primary sources, implementation rationale, tradeoffs, and remaining comparison limits.

## License and public use

RAMShear is maintained by Yodabytz and is released under the MIT License. See [LICENSE](LICENSE).

The project is intended for macOS 12 Monterey and newer. Build and run it locally with Xcode and the macOS SDK, or create a packaged app with the commands above. A Developer ID-signed app/helper pair is required for the optional privileged system-purge helper; native cleaning works without that helper. Review the safety notes and validation limits before using Extreme Clean on important workloads.
