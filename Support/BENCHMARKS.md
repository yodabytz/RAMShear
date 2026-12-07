# Local measurements — 29 November 2026

The volatile-memory backend (the old Normal method) was tested as UID 501 on Version 12.7.6 (Build 21H1320) (x86_64). This report is evidence of real native reclamation, not a comparison against Memory Clean 2.

The test suite allocates a small 16 MB disposable cache, marks it volatile, calls the production kernel backend, and checks that the cache becomes `VM_PURGABLE_EMPTY`. No administrator authorization or memory-pressure simulation is involved. The test passed.

## Live workload trial

| Reading | Volatile-only Clean | No-op control |
|---|---:|---:|
| Kernel call duration | 2.38 ms | No cleaning call |
| Peak observed free-RAM increase | 91.0 MiB | 150.9 MiB |
| Net free-RAM change after 15 seconds | 23.8 MiB | 150.9 MiB |

During the native operation, reported discardable memory fell immediately from 34.7 MiB to 0.0 MiB. Free RAM rose immediately by 30.7 MiB. The syscall returned successfully without elevation.

Background activity moved more free RAM in the no-op control than the retained gain in the native run. These are uncontrolled sequential trials, so a rising free counter alone does not demonstrate faster apps or superiority. Swap and initial/current pressure readings were denied in the tool sandbox and remain explicitly unavailable in the raw data. Compression is recorded, but its changes cannot be attributed solely to cleaning.

Raw data, with one-second follow-up samples, is in `build/benchmark-control.json` and `build/benchmark-native.json`. Reproduce using `RAMShearBenchmark` as described in the README. Use `--mode external` to record the reference cleaner under comparable workloads.

## What remains unverified

- No side-by-side Memory Clean 2 Normal/Extreme trial has been performed.
- The new bounded allocation engine has simulated safety/cleanup tests and a real 16 MB write/release test. Full-size end-to-end Normal/Extreme trials still need a session with readable current pressure. Optional privileged system-cache purging requires interactive approval.
- Intel Monterey runtime behavior was exercised. Apple Silicon is built as part of the universal app; runtime coverage on Apple Silicon/current macOS requires another machine.
- A successful discardable-memory test proves that marked pages are discarded. It does not imply that live application allocations can be reclaimed or that every workload has disposable memory to release.

## Allocation engine update (2.1.0)

Read-only inspection of the locally installed Memory Clean 2 v2.1.2 binary showed an allocate/write/release cleaning pass, with a stronger mode repeating the pass. RAMShear now independently implements that general approach with bounded budgets, a larger two-pass Extreme mode, actual byte-based progress, cancellation, and guards for pressure, compression, swap, and elapsed time. This is a substantive backend change, not evidence of equal performance.

`build/benchmark-adaptive-extreme.json` records the first production-path attempt. The test environment denied the current pressure reading, so the allocator stopped with `pressureUnknown` and allocated **0 bytes**. The volatile-memory call still ran. The net free change was −17,166,336 bytes and the sampled peak increase was 5,451,776 bytes; neither establishes an allocation-cleaning result. No 2.6 GB gain has been reproduced here.

Run the `normal`, `extreme`, `observe`, and `external` benchmark modes from a normal Terminal session under comparable workloads to assess the full engine. Keep compressed memory and swap alongside the free-memory result; an increased free counter alone does not demonstrate a net benefit.

## 2.2.0: repair the first-pass exit

The first actual 2.1.1 Extreme report showed +711.7 MiB free, −942.1 MiB cached, +91.9 MiB available, and +33.3 MiB compressed, with unchanged swap and normal pressure. Its hard 32 MiB compressor guard ended the whole operation at 41.4% overall progress, so it never started its second pass. These are observed changes in the user's workload, not a controlled reference comparison.

2.2.0 changes that 32 MiB threshold into a soft per-pass release point for Extreme, followed by 350 ms recovery and fresh checks. Extreme now attempts up to three passes within the same 20-second total deadline. It continues only after measurable cache/discardable reclamation and retains all pressure, swap, memory-budget, cancellation, and time guards. A cumulative compression cap, bounded by physical memory and never above 128 MiB, stops further allocation; Normal retains the 32 MiB hard cap. Native volatile reclamation is repeated after each pass has released its buffers.

Regression tests verify continuation after a soft release, cumulative hard-limit enforcement across passes, no retry after warning pressure or swap growth, cancellation during recovery, zero held memory during recovery, and stopping when there is no cache progress. Real allocation tests remain small (16 MiB). A new full-size production comparison and a 2.6 GB Memory Clean 2 match have **not** been verified. The pressure guard must not be bypassed to run a large allocation trial.
