# Memory reclamation research — 29 November 2026

## The observed problem

RAMShear 2.2.0 reported 1.2 GiB more immediately free RAM, but available memory only increased from 9.225 to 9.626 GiB. It stopped during pass two at its 128 MiB compressor-growth limit. That limit was our implementation choice, not a macOS failure or an Apple-prescribed ceiling.

The supplied Dropbox screenshot (`/memclean.jpeg`, modified 17:10:24 UTC) shows Memory Clean 2 at **13.85 GB available**, **3.67 GB app memory**, **3.13 GB wired**, **3.34 GB compressed**, and **24.00 GB total**. These are readings after a reference clean; the screenshot alone does not identify which button was used or establish a controlled before/after result.

Passive `vm_stat` observation independently calculated 13.860 GiB available at 17:09:37 UTC from physical RAM minus anonymous-minus-purgeable, wired, and compressor footprint. Over the following 30 seconds it changed to 13.121 GiB without any cleaning action by the observation tool. This confirms the broad reference headroom reading and also demonstrates background variation. Raw observations are in `build/reference-observation.json`.

Compared with RAMShear's earlier result, compressor footprint was much larger. Swapout counters also increased between the earlier RAMShear run and the passive observation. Those intervals contain other system activity, so neither difference can be attributed solely to Memory Clean 2.

## What the sources establish

- [FIPLAB's Extreme Clean explanation](https://support.fiplab.com/memory-clean/is-the-extreme-clean-mode) describes a more aggressive, longer-running operation, with workload-dependent results. It does not publish the algorithm or promise a particular amount on every run.
- [FIPLAB's user guide](https://support.fiplab.com/memory-clean/guide) says repeated cleaning may reclaim additional memory and cautions that excessive repetition can make the Mac temporarily unresponsive.
- [Apple's Activity Monitor guide](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac) distinguishes app, wired, compressed, cached, and swap memory. Compression can make more RAM available; it is not, by itself, a failure condition.
- [Apple's compressed-memory overview](https://www.apple.com/media/us/osx/2013/docs/OSX_Mavericks_Core_Technology_Overview.pdf) explains that infrequently used memory is compressed, while disk paging remains a distinct mechanism. This is historical architectural context, not a claim that current systems use identical policies or algorithms.
- Apple's installed `/usr/share/man/man8/purge.8` explicitly limits `purge` to disk-cache behavior and says it does not affect anonymous allocations made with `malloc` or `vm_allocate`.
- [Apple's low-memory guidance](https://developer.apple.com/documentation/xcode/responding-to-low-memory-warnings) recommends incremental rather than very large one-shot allocations so the system can respond. RAMShear uses small chunks and checks between them; this does not constitute Apple's endorsement of a memory-cleaner utility.
- [Monterey XNU's pageout implementation](https://github.com/apple-oss-distributions/xnu/blob/xnu-8020.140.41/osfmk/vm/vm_pageout.c) and [current XNU](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/vm/vm_pageout.c) place page reclamation/compression under kernel control.

Read-only inspection of the installed Memory Clean 2 v2.1.2 executable additionally shows ordinary allocate/write/release behavior and a repeated stronger path. On this OS its displayed free-memory property is derived from total minus app/wired/compressed memory, rather than merely Mach free pages. This is local binary observation, not a published FIPLAB algorithm or proof of every release's implementation. No proprietary source or licensing logic is copied or modified.

## Implementation derived from the findings (2.3.0)

Normal remains conservative. Manual Extreme now allows more native compression instead of treating the first small compressor increase as failure. This is an independent, explicitly bounded policy:

- Up to three passes; 20 seconds total; cancel remains available.
- Temporary memory remains capped at 60% of physical RAM and 12 GiB, with the existing available-memory reserve.
- Overall compressor-footprint growth is bounded to 1/12 of physical RAM, capped at 2 GiB; a smaller per-pass release threshold is capped at 512 MiB. On a 24 GiB Mac these are 2 GiB overall and 512 MiB per pass.
- Overall new paging is bounded by both reported swap-usage growth and swapout page counts: 1/96 of physical RAM, capped at 256 MiB. Normal retains zero paging allowance. Native page sizes are used for Intel and Apple Silicon. The stricter signal wins.
- Each 16 MiB Extreme allocation yields briefly before proceeding, giving the VM system more time to react. Unknown pressure, warning/critical pressure, cancellation, deadline, allocation failure, and exhausted headroom stop allocation and release buffers.
- Further passes require a net available-memory gain or observable cache/discardable reclamation. Compression-driven available-memory gains now qualify even if the file-cache size stays constant.
- Available memory is calculated from bounded app/wired/compressed components, matching the reference’s displayed quantity. Results prioritize available-memory gain. Converting cache into free pages is recorded separately and cannot masquerade as the requested available-memory increase. App memory, wired memory, native page size, actual limits, and zero held temporary memory after cleanup are saved in diagnostics.

These numerical limits are RAMShear policy choices, not values recommended by Apple or guarantees of responsiveness. Guards are sampled; asynchronous VM work can continue after an allocation or release, so recorded changes can overshoot a sampled limit. Extreme can cause additional compression and limited disk paging; returning to affected apps can briefly take longer. It does not delete swap, force-quit apps, freeze other tasks, or change kernel policies. The optional privileged `purge` remains separate because it cannot substitute for anonymous-memory reclamation.

## Validation and honest limits

Tests cover safety limits, cross-pass accounting, Intel/Apple Silicon page-size conversions, paging limits, headroom-driven continuation, cleanup, and result accounting. They do not establish performance parity. Real allocation fixtures remain small; large stress tests require a macOS session where current pressure can be verified.

The next full-size comparison should use equivalent workloads before either cleaner has run, record available/app/wired/compressed/swap changes and latency, and repeat in both orders. A clean immediately after another cleaner has already reclaimed memory is a different starting workload. No 12–13 GiB outcome or runtime speed improvement is guaranteed by this research.
