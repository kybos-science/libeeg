package science.kybos.libeeg;

import java.nio.charset.StandardCharsets;

public final class Smoke {
    public static void main(String[] args) {
        String[] commands = {"v6", "s", "h", "p1041", "s", "dc001", "dc001", "L1", "s"};
        for (int i = 0; i < commands.length; i++) {
            AthenaNative.Command cmd = AthenaNative.command(i);
            assert cmd.bytes[0] == cmd.bytes.length - 1;
            assert new String(cmd.bytes, 1, cmd.bytes.length - 1,
                              StandardCharsets.US_ASCII).equals(commands[i] + "\n");
            assert cmd.delayMs > 0;
        }
        assert AthenaNative.command(9) == null;
        assert AthenaNative.command(255).bytes[1] == 'h';
        assert !AthenaNative.hasSamples(new byte[0]);
        assert !AthenaNative.hasSamples(new byte[513]);
        byte[] data = new byte[42];
        data[0] = 42;
        data[1] = 23;
        data[9] = 0x12;
        data[14] = 77;
        assert AthenaNative.hasSamples(data);
        int[] seen = {0};
        int frames = AthenaNative.decode(data, (sequence, offset, channels, counts) -> {
            assert sequence == 23 && channels == 8 && counts.length == 16;
            assert counts[0] == 77;
            seen[0]++;
        });
        assert seen[0] == 1 && frames == 2;
        data[9] = 0x11;
        assert AthenaNative.decode(data, null) == 4;
        data[9] = (byte)0xff;
        assert AthenaNative.decode(data, null) == -1;
        System.out.println("Android JNI command, decode and malformed packet tests passed");
    }
}
