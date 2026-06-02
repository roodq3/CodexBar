import CodexBarCore
@preconcurrency import CoreBluetooth
import Foundation
import Observation

struct BluetoothDiscoveredDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
}

@MainActor
@Observable
final class BluetoothUsageBridge: NSObject {
    static let shared = BluetoothUsageBridge()

    static let serviceUUID = CBUUID(string: "C0DE7BA5-0001-4B1E-8D7A-5C0D3B7A0001")
    static let snapshotCharacteristicUUID = CBUUID(string: "C0DE7BA5-0002-4B1E-8D7A-5C0D3B7A0001")
    static let ackCharacteristicUUID = CBUUID(string: "C0DE7BA5-0003-4B1E-8D7A-5C0D3B7A0001")

    var isEnabled = false
    var isScanning = false
    var isConnected = false
    var authorizationText = L("bluetooth_status_idle")
    var connectionStatus = L("bluetooth_status_idle")
    var lastPushStatus: String?
    var lastPushAt: Date?
    var discoveredDevices: [BluetoothDiscoveredDevice] = []

    @ObservationIgnored private weak var settings: SettingsStore?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var connectedPeripheral: CBPeripheral?
    @ObservationIgnored private var snapshotCharacteristic: CBCharacteristic?
    @ObservationIgnored private var pendingPayload: Data?
    @ObservationIgnored private var pendingReason: String?
    @ObservationIgnored private var pendingFrames: [String] = []
    @ObservationIgnored private var pendingFrameIndex = 0

    override private init() {
        super.init()
    }

    func configure(settings: SettingsStore) {
        self.settings = settings
        self.isEnabled = settings.bluetoothPushEnabled
        if self.isEnabled, settings.bluetoothAutoReconnectEnabled {
            self.ensureCentral()
        }
    }

    func settingsDidChange() {
        guard let settings else { return }
        self.isEnabled = settings.bluetoothPushEnabled
        if self.isEnabled {
            self.ensureCentral()
            if settings.bluetoothAutoReconnectEnabled {
                self.connectBoundPeripheralIfPossible()
            }
        } else {
            self.stopScanning()
            self.disconnect()
        }
    }

    func startScanning() {
        guard self.isEnabled else {
            self.connectionStatus = L("bluetooth_status_disabled")
            return
        }
        self.ensureCentral()
        guard self.central?.state == .poweredOn else {
            self.connectionStatus = L("bluetooth_status_waiting_power")
            return
        }
        self.discoveredDevices = []
        self.isScanning = true
        self.connectionStatus = L("bluetooth_status_scanning")
        self.central?.scanForPeripherals(
            withServices: [Self.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScanning() {
        self.central?.stopScan()
        self.isScanning = false
        if !self.isConnected {
            self.connectionStatus = L("bluetooth_status_idle")
        }
    }

    func connect(deviceID: UUID) {
        guard let peripheral = self.peripherals[deviceID] else { return }
        self.settings?.bluetoothBoundPeripheralIdentifier = deviceID.uuidString
        self.connect(peripheral)
    }

    func disconnect() {
        guard let peripheral = self.connectedPeripheral else { return }
        self.central?.cancelPeripheralConnection(peripheral)
    }

    func forgetDevice() {
        self.settings?.bluetoothBoundPeripheralIdentifier = nil
        self.disconnect()
        self.discoveredDevices = []
        self.peripherals = [:]
        self.connectionStatus = L("bluetooth_status_idle")
    }

    func enqueue(payloadData: Data, reason: String) {
        guard self.isEnabled else { return }
        self.pendingPayload = payloadData
        self.pendingReason = reason
        self.ensureCentral()
        if self.isConnected, self.snapshotCharacteristic != nil {
            self.startPendingWrite()
        } else if self.settings?.bluetoothAutoReconnectEnabled == true {
            self.connectBoundPeripheralIfPossible()
        }
    }

    func recordPushFailure(_ message: String) {
        self.lastPushStatus = String(format: L("bluetooth_push_failed_format"), message)
    }

    private func ensureCentral() {
        guard self.central == nil else { return }
        self.central = CBCentralManager(delegate: self, queue: nil)
        self.updateAuthorizationText()
    }

    private func updateAuthorizationText() {
        switch CBManager.authorization {
        case .allowedAlways:
            self.authorizationText = L("bluetooth_permission_allowed")
        case .denied, .restricted:
            self.authorizationText = L("bluetooth_permission_denied")
        case .notDetermined:
            self.authorizationText = L("bluetooth_permission_not_determined")
        @unknown default:
            self.authorizationText = L("bluetooth_permission_unknown")
        }
    }

    private func connectBoundPeripheralIfPossible() {
        guard let raw = self.settings?.bluetoothBoundPeripheralIdentifier,
              let id = UUID(uuidString: raw)
        else { return }
        if let peripheral = self.peripherals[id] {
            self.connect(peripheral)
            return
        }
        guard let central else { return }
        let matches = central.retrievePeripherals(withIdentifiers: [id])
        guard let peripheral = matches.first else {
            self.startScanning()
            return
        }
        self.peripherals[id] = peripheral
        self.connect(peripheral)
    }

    private func connect(_ peripheral: CBPeripheral) {
        self.stopScanning()
        self.connectionStatus = String(
            format: L("bluetooth_status_connecting_format"),
            peripheral.name ?? "m5cardputer")
        self.central?.connect(peripheral)
    }

    private func startPendingWrite() {
        guard let payload = self.pendingPayload,
              let peripheral = self.connectedPeripheral,
              self.snapshotCharacteristic != nil
        else { return }
        do {
            let maximumWriteLength = peripheral.maximumWriteValueLength(for: .withResponse)
            let rawChunkSize = max(16, min(128, maximumWriteLength / 2))
            self.pendingFrames = try BluetoothSnapshotChunkCodec.frames(
                data: payload,
                maximumPayloadBytes: rawChunkSize)
            self.pendingFrameIndex = 0
            self.writeNextFrame()
        } catch {
            self.recordPushFailure(error.localizedDescription)
        }
    }

    private func writeNextFrame() {
        guard self.pendingFrameIndex < self.pendingFrames.count,
              let peripheral = self.connectedPeripheral,
              let characteristic = self.snapshotCharacteristic,
              let data = self.pendingFrames[self.pendingFrameIndex].data(using: .utf8)
        else {
            self.completePendingWrite()
            return
        }
        peripheral.writeValue(data, for: characteristic, type: .withResponse)
    }

    private func completePendingWrite() {
        guard !self.pendingFrames.isEmpty else { return }
        self.lastPushAt = Date()
        let reason = self.pendingReason ?? "refresh"
        self.lastPushStatus = String(format: L("bluetooth_push_sent_format"), reason, self.pendingFrames.count)
        self.pendingPayload = nil
        self.pendingReason = nil
        self.pendingFrames = []
        self.pendingFrameIndex = 0
    }
}

extension BluetoothUsageBridge: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        self.updateAuthorizationText()
        switch central.state {
        case .poweredOn:
            self.connectionStatus = L("bluetooth_status_ready")
            if self.settings?.bluetoothAutoReconnectEnabled == true {
                self.connectBoundPeripheralIfPossible()
            }
        case .poweredOff:
            self.connectionStatus = L("bluetooth_status_powered_off")
        case .unauthorized:
            self.connectionStatus = L("bluetooth_permission_denied")
        case .unsupported:
            self.connectionStatus = L("bluetooth_status_unsupported")
        default:
            self.connectionStatus = L("bluetooth_status_waiting_power")
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData _: [String: Any],
        rssi RSSI: NSNumber)
    {
        let target = self.settings?.bluetoothTargetDeviceName.lowercased() ?? "m5cardputer"
        let name = peripheral.name ?? L("bluetooth_unknown_device")
        guard name.lowercased().contains(target) else { return }
        self.peripherals[peripheral.identifier] = peripheral
        let device = BluetoothDiscoveredDevice(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        if let index = self.discoveredDevices.firstIndex(where: { $0.id == device.id }) {
            self.discoveredDevices[index] = device
        } else {
            self.discoveredDevices.append(device)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        self.connectedPeripheral = peripheral
        self.connectedPeripheral?.delegate = self
        self.isConnected = true
        self.connectionStatus = String(format: L("bluetooth_status_connected_format"), peripheral.name ?? "m5cardputer")
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Swift.Error?)
    {
        self.isConnected = false
        self.connectedPeripheral = nil
        self.snapshotCharacteristic = nil
        self.connectionStatus = error == nil
            ? L("bluetooth_status_disconnected")
            : String(format: L("bluetooth_status_disconnected_error_format"), error?.localizedDescription ?? "")
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Swift.Error?) {
        self.connectionStatus = String(
            format: L("bluetooth_status_connect_failed_format"),
            error?.localizedDescription ?? "")
    }
}

extension BluetoothUsageBridge: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Swift.Error?) {
        if let error {
            self.connectionStatus = String(
                format: L("bluetooth_status_service_failed_format"),
                error.localizedDescription)
            return
        }
        peripheral.services?.forEach { service in
            guard service.uuid == Self.serviceUUID else { return }
            peripheral.discoverCharacteristics(
                [Self.snapshotCharacteristicUUID, Self.ackCharacteristicUUID],
                for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Swift.Error?)
    {
        if let error {
            self.connectionStatus = String(
                format: L("bluetooth_status_characteristic_failed_format"),
                error.localizedDescription)
            return
        }
        guard service.uuid == Self.serviceUUID else { return }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == Self.snapshotCharacteristicUUID {
                self.snapshotCharacteristic = characteristic
            } else if characteristic.uuid == Self.ackCharacteristicUUID,
                      characteristic.properties.contains(.notify)
            {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        if self.snapshotCharacteristic != nil {
            self.connectionStatus = L("bluetooth_status_ready_to_push")
            self.startPendingWrite()
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Swift.Error?)
    {
        if let error {
            self.recordPushFailure(error.localizedDescription)
            return
        }
        guard characteristic.uuid == Self.snapshotCharacteristicUUID else { return }
        self.pendingFrameIndex += 1
        self.writeNextFrame()
    }
}
