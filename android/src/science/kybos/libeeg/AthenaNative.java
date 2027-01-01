package science.kybos.libeeg;

import java.util.Arrays;

/** Java bindings to the Zig driver. Packet callbacks are synchronous. */
public final class AthenaNative {
    static { System.loadLibrary("eeg_android"); }
    private AthenaNative() {}

    static final class Command {
        final byte[] bytes;
        final int delayMs;
        Command(byte[] bytes, int delayMs) {
            this.bytes = bytes;
            this.delayMs = delayMs;
        }
    }

    static Command command(int index) {
        byte[] buffer = new byte[7];
        int[] delay = new int[1];
        int n = encode(index, buffer, delay);
        if (n < 0) throw new IllegalStateException("Driver command failed");
        return n == 0 ? null : new Command(Arrays.copyOf(buffer, n), delay[0]);
    }

    public interface Samples {
        void block(int sequence, int offset, int channels, int[] frameMajorCounts);
    }

    private static native int encode(int index, byte[] destination, int[] delay);
    static boolean hasSamples(byte[] data) { return decode(data, null) > 0; }

    /** Returns frame count or -1 on malformed input. Earlier valid blocks may have been delivered. */
    public static native int decode(byte[] data, Samples listener);
}
