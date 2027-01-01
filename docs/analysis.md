# Streaming EEG analysis

Use the [Zig module](../src/analysis.zig) as `eeg.analysis`, or include [eeg_analysis.h](../include/eeg_analysis.h) and check `eeg_analysis_version() == EEG_ANALYSIS_VERSION`. Analysis API 1 adds symbols alongside driver ABI 2. Existing raw hosts can continue decoding with no analyzer.

## Feeding the analyzer

Create one serialized analyzer per slot and per person. Keep the same profile until you close it. C allocates a fixed amount of memory at open. Zig callers can own the state directly. Neither path allocates on each notification.

- For complete messages, start with `eeg_athena_config(slot)` and `eeg_analyzer_open`. Pass the same driver, one whole notification and a monotonic current time to `eeg_analyzer_feed`. Provide strictly increasing host ordinals within each connection epoch. Call `eeg_analyzer_tick` during silence and handle a timeout exactly like a quality failure. Use a new epoch on reconnect. Close the handle once.
- For an already sequenced stream, call `eeg_analyzer_push` with integer counts. The host owns gap detection, timestamps and resets. Supply the actual rails and sample rate for this device. The [C regression](../tests/analysis.c) demonstrates both input paths. Use one path per instance.
- Copy any feature data needed after the callback returns. Never reenter the analyzer from its callback. Counts and first/last sample references describe acquisition order. Acceptance into the accumulator precedes window-level checks, so the accepted sample count alone does not establish quality.

## Quality and continuity

The message path checks the entire notification for broken framing, missing slots, changed layouts, movement flags and packet counter discontinuities before accumulating. It decodes a second time to process samples without retaining a notification-sized buffer. A driver must decode deterministically. Counter tracking is configurable, with 0 disabling it and 256 selecting the Athena assumption of one shared wrapping counter. A repeated counter triggers an interruption even if the notification differs. The raw driver still exposes every block.

The Athena profile uses candidate labels TP9, AF7, AF8, TP10, then four auxiliary slots from the [OpenMuse channel table](https://github.com/DominiqueMakowski/OpenMuse/blob/a9be252188321e269537eabf609bc207be293f8c/OpenMuse/decode.py). Verify these against the firmware and preset before interpreting signals. The profile flags a motion block if any signed gyro axis in its three records reaches magnitude 4096 raw counts. The analyzer drops that notification, including any earlier EEG blocks in it.

The default raw-count gates reject rails at 0 and 16383, a change over 1024 between consecutive counts, centered RMS below 1 or above 1024, and input at least 500 ms old. A host can veto input with `contact_ok = 0` using an independent contact indicator. Passing 1 simply allows processing. These heuristics cannot measure impedance, confirm good contact or classify all motion, muscle and eye artifacts. Tune thresholds using the intended hardware.

## Features and calibration

Windows are nonoverlapping. The default uses 256 frames at 256 Hz. The six values are centered RMS in counts followed by delta [1,4), theta [4,8), alpha [8,13), beta [13,30) and gamma [30,45) power in counts squared. The estimator subtracts the mean, applies a periodic Hann window and integrates one-sided FFT bins by center frequency. For transform length N, each included bin contributes 2 |X|² / (N Σ w²). Spectral leakage across an edge is expected. Windows shorter than one second return RMS only with `spectral = 0`. Longer windows require a power of two, up to 1024 samples. Rates must be 128–1024 Hz.

Use 0 calibration windows to disable normalization or at least 2 to build a reference. Each clean window contributes once until the configured count is reached. The following windows report deviations from that frozen mean in population standard deviations. A zero deviation yields zero score and should be treated as an unavailable scale. The default four windows are for quick experiments. The independent rolling summary contains at most eight consecutive clean windows.

A failure discards partial and recent statistics. A new epoch, channel layout change, missing slot or explicit reset with `clear_baseline = 1` also discards the reference. All statistics are local to the analyzer and disappear on close. The application decides how to present or respond to features. No mental-state labels are inferred.

Run `./scripts/test` and `./scripts/bench` at the repository root. The analysis benchmark checks generated 10 Hz data, counter wrap, window boundaries and expected normalized results. It excludes Bluetooth, audio synthesis and radio energy.
