import XCTest
import CoreBluetoothMock
@testable import TraceCore

private struct VirtualPeripheral: CBMPeripheralSpecDelegate {}

private final class Observer: NSObject, CBMCentralManagerDelegate, CBMPeripheralDelegate {
    let profile = SpeedVehicleProfile.mmax2
    let done: XCTestExpectation
    let spec: CBMPeripheralSpec
    let characteristic: CBMCharacteristicMock
    var peer: CBMPeripheral?
    var observedKPH: Double?
    init(done: XCTestExpectation, spec: CBMPeripheralSpec, characteristic: CBMCharacteristicMock) {
        self.done = done
        self.spec = spec
        self.characteristic = characteristic
    }
    func centralManagerDidUpdateState(_ central: CBMCentralManager) {
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: [CBMUUID(string: profile.service)])
        }
    }
    func centralManager(_ central: CBMCentralManager, didDiscover peripheral: CBMPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        central.stopScan()
        peer = peripheral
        central.connect(peripheral)
    }
    func centralManager(_ central: CBMCentralManager, didConnect peripheral: CBMPeripheral) {
        peripheral.delegate = self
        peripheral.discoverServices([CBMUUID(string: profile.service)])
    }
    func peripheral(_ peripheral: CBMPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == CBMUUID(string: profile.service) }) else { return }
        peripheral.discoverCharacteristics([characteristic.uuid], for: service)
    }
    func peripheral(_ peripheral: CBMPeripheral, didDiscoverCharacteristicsFor service: CBMService, error: Error?) {
        guard let rx = service.characteristics?.first(where: { $0.uuid == characteristic.uuid }) else { return }
        peripheral.setNotifyValue(true, for: rx)
    }
    func peripheral(_ peripheral: CBMPeripheral, didUpdateNotificationStateFor c: CBMCharacteristic, error: Error?) {
        guard c.isNotifying, error == nil else { return }
        spec.simulateValueUpdate(Data([0x5a, 0xa5, 2, 1, 62, 1, 38, 200, 0]), for: characteristic)
    }
    func peripheral(_ peripheral: CBMPeripheral, didUpdateValueFor c: CBMCharacteristic, error: Error?) {
        guard c.uuid == characteristic.uuid, let data = c.value, data.count == 9 else { return }
        let bytes = Array(data)
        observedKPH = profile.decode(source: bytes[3], destination: bytes[4], command: bytes[5],
                                     register: bytes[6], payload: Array(bytes[7...]),
                                     expectedRegister: profile.speedRegister, replyCommand: nil)
        done.fulfill()
    }
}

final class ProfileNotificationTests: XCTestCase {
    func testDiscoveredSubscriptionSuppliesProductionProfileDecoder() {
        let profile = SpeedVehicleProfile.mmax2
        let serviceID = CBMUUID(string: profile.service)
        let rx = CBMCharacteristicMock(type: CBMUUID(string: profile.notify), properties: [.notify],
                                       descriptors: CBMClientCharacteristicConfigurationDescriptorMock())
        let service = CBMServiceMock(type: serviceID, primary: true, characteristics: rx)
        let spec = CBMPeripheralSpec.simulatePeripheral(proximity: .near)
            .advertising(advertisementData: [CBMAdvertisementDataServiceUUIDsKey: [serviceID],
                                             CBMAdvertisementDataIsConnectable: true], withInterval: 0.05)
            .connectable(name: "Trace fixture", services: [service], delegate: VirtualPeripheral(),
                         connectionInterval: 0.03, supervisionTimeout: 0, mtu: 23).build()
        CBMCentralManagerMock.simulateInitialState(.poweredOn)
        CBMCentralManagerMock.simulatePeripherals([spec])
        let done = expectation(description: "notification decoded")
        let observer = Observer(done: done, spec: spec, characteristic: rx)
        let central = CBMCentralManagerMock(delegate: observer, queue: nil)
        wait(for: [done], timeout: 8)
        XCTAssertEqual(observer.observedKPH, 20)
        if let peer = observer.peer { central.cancelPeripheralConnection(peer) }
        CBMCentralManagerMock.simulatePeripherals([])
    }
}
