import CodexBarCore
import SwiftUI

@MainActor
struct BluetoothPane: View {
    @Bindable var settings: SettingsStore
    @Bindable var store: UsageStore
    @State private var bluetooth = BluetoothUsageBridge.shared

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(contentSpacing: 12) {
                    Text(L("section_bluetooth_push"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    PreferenceToggleRow(
                        title: L("bluetooth_push_enabled_title"),
                        subtitle: L("bluetooth_push_enabled_subtitle"),
                        binding: self.$settings.bluetoothPushEnabled)

                    PreferenceToggleRow(
                        title: L("bluetooth_auto_reconnect_title"),
                        subtitle: L("bluetooth_auto_reconnect_subtitle"),
                        binding: self.$settings.bluetoothAutoReconnectEnabled)
                        .disabled(!self.settings.bluetoothPushEnabled)

                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("bluetooth_target_name_title"))
                                .font(.body)
                            Text(L("bluetooth_target_name_subtitle"))
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        TextField(
                            L("bluetooth_target_name_placeholder"),
                            text: self.$settings.bluetoothTargetDeviceName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                            .disabled(!self.settings.bluetoothPushEnabled)
                    }
                }

                Divider()

                SettingsSection(contentSpacing: 12) {
                    Text(L("section_bluetooth_devices"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(self.bluetooth.connectionStatus)
                            .font(.body)
                        Text(self.bluetooth.authorizationText)
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 10) {
                        Button(self.bluetooth.isScanning ? L("bluetooth_stop_scan") : L("bluetooth_scan")) {
                            if self.bluetooth.isScanning {
                                self.bluetooth.stopScanning()
                            } else {
                                self.bluetooth.startScanning()
                            }
                        }
                        .disabled(!self.settings.bluetoothPushEnabled)

                        Button(L("bluetooth_disconnect")) {
                            self.bluetooth.disconnect()
                        }
                        .disabled(!self.bluetooth.isConnected)

                        Button(L("bluetooth_forget_device")) {
                            self.bluetooth.forgetDevice()
                        }
                        .disabled(self.settings.bluetoothBoundPeripheralIdentifier == nil)
                    }

                    if self.bluetooth.discoveredDevices.isEmpty {
                        Text(L("bluetooth_no_devices"))
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(self.bluetooth.discoveredDevices) { device in
                                BluetoothDeviceRow(device: device) {
                                    self.bluetooth.connect(deviceID: device.id)
                                }
                            }
                        }
                    }
                }

                Divider()

                SettingsSection(contentSpacing: 8) {
                    Text(L("section_bluetooth_protocol"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    Text(L("bluetooth_protocol_summary"))
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let lastPushStatus = self.bluetooth.lastPushStatus {
                        Text(lastPushStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let lastPushAt = self.bluetooth.lastPushAt {
                        Text(String(
                            format: L("bluetooth_last_push_format"),
                            UsageFormatter.updatedString(from: lastPushAt)))
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .onAppear {
            self.bluetooth.configure(settings: self.settings)
        }
    }
}

@MainActor
private struct BluetoothDeviceRow: View {
    let device: BluetoothDiscoveredDevice
    let connect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(self.device.name)
                    .font(.subheadline.weight(.semibold))
                Text(String(format: L("bluetooth_rssi_format"), self.device.rssi))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Button(L("bluetooth_connect"), action: self.connect)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.8)))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1))
    }
}
