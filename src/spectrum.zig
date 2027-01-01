//! Single-window spectral estimates in squared input units. Bands contain
//! FFT bin centers in [1,4), [4,8), [8,13), [13,30) and [30,45) Hz.
const std = @import("std");

const max_size = 1024;
const edges = [_]usize{ 1, 4, 8, 13, 30, 45 };
const Complex = struct { re: f64, im: f64 };

pub const Spectrum = struct {
    n: usize,
    first_bin: [edges.len]usize,
    scale: f64,
    window: [max_size]f64,
    reversed: [max_size]u16,
    twiddle: [max_size / 2]Complex,
    scratch: [max_size]Complex,

    /// n must be a power of two in 128..1024, with 128 <= rate <= n.
    /// Precompute all coefficients and the bit reversal permutation once.
    pub fn init(n: usize, rate: u32) Spectrum {
        std.debug.assert(rate >= 128 and rate <= n and n <= max_size and n & (n - 1) == 0);
        var self: Spectrum = undefined;
        self.n = n;
        for (edges, 0..) |hz, i| {
            // ceil(hz / bin_width), including nonintegral sample-rate ratios.
            self.first_bin[i] = (hz * n + rate - 1) / rate;
        }
        const length: f64 = @floatFromInt(n);
        const shift: u4 = @intCast(16 - @ctz(n));
        var energy: f64 = 0;
        for (0..n) |i| {
            self.reversed[i] = @bitReverse(@as(u16, @intCast(i))) >> shift;
            const angle = 2.0 * std.math.pi * @as(f64, @floatFromInt(i)) / length;
            const cosine = @cos(angle);
            if (i < n / 2) self.twiddle[i] = .{ .re = cosine, .im = -@sin(angle) };
            const w = 0.5 - 0.5 * cosine; // Periodic Hann
            self.window[i] = w;
            energy += w * w;
        }
        // Integrate the one-sided periodogram over bins of width rate/n.
        // DC and Nyquist are outside all bands, so every included bin doubles.
        self.scale = 2.0 / (length * energy);
        return self;
    }

    /// Supply exactly n finite samples in acquisition order. Scratch storage
    /// belongs to this instance. Calls must be serialized.
    pub fn powers(self: *Spectrum, samples: []const f64) [5]f64 {
        std.debug.assert(samples.len == self.n);
        var sum: f64 = 0;
        for (samples) |x| sum += x;
        const mean = sum / @as(f64, @floatFromInt(self.n));
        for (samples, 0..) |x, i| {
            self.scratch[self.reversed[i]] = .{ .re = (x - mean) * self.window[i], .im = 0 };
        }

        // Iterative radix-2 decimation in time. Each stage pairs adjacent
        // half-windows and samples the same table with a different stride.
        var half: usize = 1;
        while (half < self.n) : (half *= 2) {
            const stride = self.n / (2 * half);
            var base: usize = 0;
            while (base < self.n) : (base += 2 * half) {
                for (0..half) |j| {
                    const a = self.scratch[base + j];
                    const b = self.scratch[base + j + half];
                    const w = self.twiddle[j * stride];
                    const re = b.re * w.re - b.im * w.im;
                    const im = b.re * w.im + b.im * w.re;
                    self.scratch[base + j] = .{ .re = a.re + re, .im = a.im + im };
                    self.scratch[base + j + half] = .{ .re = a.re - re, .im = a.im - im };
                }
            }
        }

        var out: [5]f64 = @splat(0);
        for (&out, 0..) |*power, i| {
            for (self.scratch[self.first_bin[i]..self.first_bin[i + 1]]) |bin| {
                power.* += bin.re * bin.re + bin.im * bin.im;
            }
            power.* *= self.scale;
        }
        return out;
    }
};

test "isolated tones yield their mean-square power and no DC contribution" {
    var fft = Spectrum.init(512, 256);
    var samples: [512]f64 = undefined;
    for ([_]f64{ 2, 6, 10, 20, 40 }, 0..) |hz, band| {
        for (&samples, 0..) |*x, i| {
            x.* = 8192 + 20 * @sin(2 * std.math.pi * hz * @as(f64, @floatFromInt(i)) / 256);
        }
        for (fft.powers(&samples), 0..) |power, j| {
            try std.testing.expectApproxEqAbs(@as(f64, if (j == band) 200 else 0), power, 1e-9);
        }
    }
    // A previous spectrum must not contaminate the next window.
    @memset(&samples, 8192);
    try std.testing.expectEqual(@as([5]f64, @splat(0)), fft.powers(&samples));
}

test "periodic Hann splits an exact band-edge tone across three bins" {
    var fft = Spectrum.init(256, 256);
    var samples: [256]f64 = undefined;
    for ([_]f64{ 4, 8, 13, 30, 45 }, 0..) |hz, lower| {
        for (&samples, 0..) |*x, i| {
            x.* = 6 * @cos(2 * std.math.pi * hz * @as(f64, @floatFromInt(i)) / 256);
        }
        // Total power 18, with 3 in each side lobe and 12 in the center.
        // The bin centered exactly at 45 Hz falls outside every band.
        for (fft.powers(&samples), 0..) |power, j| {
            const expected: f64 = if (j == lower) 3 else if (j == lower + 1) 15 else 0;
            try std.testing.expectApproxEqAbs(expected, power, 1e-10);
        }
    }
}

test "non-bin-aligned signals agree with direct DFT across supported transform sizes" {
    var input: [max_size]f64 = undefined;
    for (&input, 0..) |*x, i| {
        const t: f64 = @floatFromInt(i);
        x.* = 30 + @sin(0.13 * t) + 2 * @cos(0.019 * t * t);
    }
    for ([_]usize{ 128, 256, 512, 1024 }, [_]u32{ 128, 173, 250, 1024 }) |n, rate| {
        var fft = Spectrum.init(n, rate);
        const length: f64 = @floatFromInt(n);
        const fs: f64 = @floatFromInt(rate);
        const actual = fft.powers(input[0..n]);
        var mean: f64 = 0;
        for (input[0..n]) |x| mean += x / length;
        var expected: [5]f64 = @splat(0);
        for (1..n / 2) |k| {
            const index: f64 = @floatFromInt(k);
            const hz = index * fs / length;
            if (hz < 1 or hz >= 45) continue;
            const band: usize = if (hz < 4) 0 else if (hz < 8) 1 else if (hz < 13) 2 else if (hz < 30) 3 else 4;
            var re: f64 = 0;
            var im: f64 = 0;
            for (input[0..n], 0..) |x, i| {
                const phase = std.math.pi * @as(f64, @floatFromInt(i)) / length;
                const windowed = (x - mean) * @sin(phase) * @sin(phase);
                re += windowed * @cos(2 * phase * index);
                im -= windowed * @sin(2 * phase * index);
            }
            // Sum of squared periodic Hann weights is 3N/8.
            expected[band] += 16 * (re * re + im * im) / (3 * length * length);
        }
        for (expected, actual) |want, got| try std.testing.expectApproxEqAbs(want, got, 1e-10);
    }
}
