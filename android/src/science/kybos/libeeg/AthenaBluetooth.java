package science.kybos.libeeg;

import android.annotation.SuppressLint;
import android.bluetooth.*;
import android.bluetooth.le.*;
import android.content.Context;
import android.os.*;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;

/** Foreground client. Public calls and callbacks run on the main thread. */
@SuppressLint("MissingPermission")
public final class AthenaBluetooth implements AutoCloseable {
    public interface Listener {
        void device(String address, String name);
        void packet(long epoch, long ordinal, long arrivalNs, int source, byte[] bytes);
        void ended(String error);
        default void scanFinished() {}
    }

    private static final UUID SERVICE = UUID.fromString("0000fe8d-0000-1000-8000-00805f9b34fb");
    private static final UUID CCC = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private static final UUID[] IDS = {
        UUID.fromString("273e0001-4c4d-454d-96be-f03bac821358"),
        UUID.fromString("273e0013-4c4d-454d-96be-f03bac821358"),
        UUID.fromString("273e0014-4c4d-454d-96be-f03bac821358")
    };
    private enum Phase { IDLE, SCAN, SELECT, CONNECT, MTU, SERVICES, SUBSCRIBE, WRITE, DELAY, LIVE }
    private Phase phase = Phase.IDLE;
    private final Context app;
    private final Listener listener;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Map<String, BluetoothDevice> devices = new HashMap<>();
    private BluetoothLeScanner scanner;
    private ScanCallback scanCallback;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic control;
    private BluetoothGattDescriptor pending;
    private int index, command, delay;
    private long epoch, ordinal, lastSample;
    private final Runnable timeout = () -> finish("Timed out during " + phase);
    private final Runnable watchdog = this::checkStream;

    public AthenaBluetooth(Context context, Listener listener) {
        this.app = context.getApplicationContext();
        this.listener = java.util.Objects.requireNonNull(listener);
    }
    private static void mainThread() {
        if (Looper.myLooper() != Looper.getMainLooper())
            throw new IllegalStateException("Use the main thread");
    }
    private void operation(Runnable action) {
        try { action.run(); }
        catch (SecurityException | IllegalStateException e) { finish("Bluetooth operation failed: " + phase); }
    }

    public void scan() {
        mainThread();
        if (phase != Phase.IDLE) throw new IllegalStateException("Close the current session first");
        phase = Phase.SCAN;
        operation(() -> {
            BluetoothManager manager = app.getSystemService(BluetoothManager.class);
            BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
            scanner = adapter == null ? null : adapter.getBluetoothLeScanner();
            if (scanner == null) { finish("Bluetooth unavailable"); return; }
            scanCallback = new ScanCallback() {
                @Override public void onScanResult(int type, ScanResult result) {
                    if (this != scanCallback || phase != Phase.SCAN) return;
                    BluetoothDevice device = result.getDevice();
                    String id = device.getAddress();
                    if (devices.put(id, device) == null) {
                        ScanRecord record = result.getScanRecord();
                        listener.device(id, record == null ? null : record.getDeviceName());
                    }
                }
                @Override public void onScanFailed(int code) {
                    if (this == scanCallback) finish("Scan failed: " + code);
                }
            };
            ScanFilter filter = new ScanFilter.Builder().setServiceUuid(new ParcelUuid(SERVICE)).build();
            scanner.startScan(Collections.singletonList(filter),
                    new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_BALANCED).build(),
                    scanCallback);
            handler.postDelayed(() -> {
                if (phase == Phase.SCAN) {
                    stopScan();
                    phase = Phase.SELECT;
                    listener.scanFinished();
                }
            }, 10000);
        });
    }

    private void stopScan() {
        ScanCallback callback = scanCallback;
        scanCallback = null;
        if (callback != null) {
            try { scanner.stopScan(callback); } catch (SecurityException | IllegalStateException ignored) {}
        }
        scanner = null;
    }

    public void connect(String address) {
        mainThread();
        BluetoothDevice device = devices.get(address);
        if (device == null || (phase != Phase.SCAN && phase != Phase.SELECT))
            throw new IllegalArgumentException("Select a device from this scan");
        stopScan();
        devices.clear();
        handler.removeCallbacksAndMessages(null);
        phase = Phase.CONNECT;
        epoch++;
        ordinal = lastSample = 0;
        command = index = 0;
        handler.postDelayed(timeout, 25000);
        operation(() -> {
            gatt = device.connectGatt(app, false, callbacks, BluetoothDevice.TRANSPORT_LE,
                                      BluetoothDevice.PHY_LE_1M_MASK, handler);
            if (gatt == null) finish("Connection unavailable");
        });
    }

    @SuppressWarnings("deprecation")
    private void subscribe() {
        if (index == IDS.length) { advance(); return; }
        BluetoothGattService service = gatt.getService(SERVICE);
        BluetoothGattCharacteristic ch = service == null ? null : service.getCharacteristic(IDS[index]);
        if (ch == null || (ch.getProperties() & BluetoothGattCharacteristic.PROPERTY_NOTIFY) == 0) {
            finish("Missing Athena notification characteristic");
            return;
        }
        if (index == 0) {
            if ((ch.getProperties() & BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) == 0) {
                finish("Control does not support writes without response");
                return;
            }
            control = ch;
        }
        pending = ch.getDescriptor(CCC);
        phase = Phase.SUBSCRIBE;
        byte[] value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE;
        if (pending == null || !gatt.setCharacteristicNotification(ch, true) ||
            !(Build.VERSION.SDK_INT >= 33 ? gatt.writeDescriptor(pending, value) == 0
                  : pending.setValue(value) && gatt.writeDescriptor(pending)))
            finish("Cannot subscribe");
    }

    @SuppressWarnings("deprecation")
    private boolean write(byte[] bytes) {
        int type = BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE;
        if (Build.VERSION.SDK_INT >= 33) return gatt.writeCharacteristic(control, bytes, type) == 0;
        control.setWriteType(type);
        return control.setValue(bytes) && gatt.writeCharacteristic(control);
    }

    private void advance() {
        AthenaNative.Command next = AthenaNative.command(command);
        if (next == null) {
            phase = Phase.LIVE;
            handler.removeCallbacks(timeout);
            handler.postDelayed(watchdog, 8000);
            return;
        }
        delay = next.delayMs;
        phase = Phase.WRITE;
        if (!write(next.bytes)) finish("Cannot start Athena");
    }

    private void checkStream() {
        if (phase != Phase.LIVE) return;
        long remaining = 1000000000L - (SystemClock.elapsedRealtimeNanos() - lastSample);
        if (lastSample == 0 || remaining <= 0) finish("EEG stream stalled");
        else handler.postDelayed(watchdog, (remaining + 999999) / 1000000);
    }

    private final BluetoothGattCallback callbacks = new BluetoothGattCallback() {
        @Override public void onConnectionStateChange(BluetoothGatt client, int status, int state) {
            if (client != gatt) return;
            if (status != 0 || state == BluetoothProfile.STATE_DISCONNECTED) {
                finish("Disconnected: " + status);
            } else if (state == BluetoothProfile.STATE_CONNECTED && phase == Phase.CONNECT) {
                phase = Phase.MTU;
                operation(() -> { if (!client.requestMtu(517)) finish("MTU request failed"); });
            }
        }

        @Override public void onMtuChanged(BluetoothGatt client, int mtu, int status) {
            if (client != gatt || phase != Phase.MTU) return;
            if (status != 0 || mtu < 45) { finish("Insufficient notification MTU"); return; }
            phase = Phase.SERVICES;
            operation(() -> { if (!client.discoverServices()) finish("Discovery failed"); });
        }

        @Override public void onServicesDiscovered(BluetoothGatt client, int status) {
            if (client != gatt || phase != Phase.SERVICES) return;
            if (status != 0) finish("Discovery failed: " + status);
            else operation(AthenaBluetooth.this::subscribe);
        }

        @Override public void onDescriptorWrite(BluetoothGatt client, BluetoothGattDescriptor d, int status) {
            if (client != gatt || phase != Phase.SUBSCRIBE || d != pending) return;
            pending = null;
            if (status != 0) { finish("Subscription failed: " + status); return; }
            index++;
            operation(AthenaBluetooth.this::subscribe);
        }

        @Override public void onCharacteristicWrite(BluetoothGatt client, BluetoothGattCharacteristic ch,
                                                     int status) {
            if (client != gatt || phase != Phase.WRITE || ch != control) return;
            if (status != 0) { finish("Command failed: " + status); return; }
            phase = Phase.DELAY;
            command++;
            handler.postDelayed(() -> {
                if (client == gatt && phase == Phase.DELAY) operation(AthenaBluetooth.this::advance);
            }, delay);
        }

        @Override @SuppressWarnings("deprecation")
        public void onCharacteristicChanged(BluetoothGatt client, BluetoothGattCharacteristic ch) {
            if (Build.VERSION.SDK_INT < 33) onCharacteristicChanged(client, ch, ch.getValue());
        }

        @Override public void onCharacteristicChanged(BluetoothGatt client, BluetoothGattCharacteristic ch,
                                                        byte[] value) {
            if (client != gatt || phase != Phase.LIVE || value == null) return;
            int source = IDS[1].equals(ch.getUuid()) ? 19 : IDS[2].equals(ch.getUuid()) ? 20 : 0;
            if (source == 0) return;
            long now = SystemClock.elapsedRealtimeNanos();
            byte[] data = value.clone();
            if (AthenaNative.hasSamples(data)) {
                if (lastSample == 0) {
                    handler.removeCallbacks(watchdog);
                    handler.postDelayed(watchdog, 1000);
                } else if (now - lastSample >= 1000000000L) {
                    finish("EEG stream stalled");
                    return;
                }
                lastSample = now;
            }
            listener.packet(epoch, ordinal++, now, source, data);
        }
    };

    @Override public void close() {
        mainThread();
        finish(null);
    }

    private void finish(String error) {
        if (phase == Phase.IDLE) return;
        phase = Phase.IDLE;
        handler.removeCallbacksAndMessages(null);
        stopScan();
        devices.clear();
        BluetoothGatt client = gatt;
        if (client != null) {
            try {
                if (control != null && command > 0) write(AthenaNative.command(255).bytes);
            } catch (SecurityException | IllegalStateException ignored) {}
            gatt = null;
            control = null;
            pending = null;
            try { client.disconnect(); } catch (SecurityException | IllegalStateException ignored) {}
            try { client.close(); } catch (SecurityException | IllegalStateException ignored) {}
        }
        listener.ended(error);
    }
}
