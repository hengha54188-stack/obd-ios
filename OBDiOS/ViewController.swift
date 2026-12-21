import UIKit
import WebKit
import CoreBluetooth

// iOS 壳：原 OBD 面板 HTML/JS 原样装入 WKWebView，
// 原生 CoreBluetooth 桥接冒充安卓版 window.Android 接口，
// 事件经 window.__btEvent 回传，与安卓 v3 完全同一套协议。
final class ViewController: UIViewController, WKScriptMessageHandler,
                            CBCentralManagerDelegate, CBPeripheralDelegate {
    private var web: WKWebView!
    private var central: CBCentralManager!
    private var peripherals: [String: CBPeripheral] = [:]
    private var seen: Set<String> = []
    private var connected: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var pendingServices = 0
    private var bestWrite: (CBCharacteristic, String, Int)?
    private var bestNotify: (CBCharacteristic, String, Int)?

    private let knownW = ["fff2", "ffe1", "2af1", "ffe9", "fff1", "6e400002"]
    private let knownN = ["fff1", "ffe1", "2af0", "ffe4", "fff2", "6e400003"]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.024, green: 0.043, blue: 0.071, alpha: 1)
        overrideUserInterfaceStyle = .dark
        let cfg = WKWebViewConfiguration()
        let bridge = """
        window.Android = {
          isEnabled: function(){ return true; },
          requestEnable: function(){ window.webkit.messageHandlers.obd.postMessage({cmd:'requestEnable'}); },
          scan: function(){ window.webkit.messageHandlers.obd.postMessage({cmd:'scan'}); },
          stopScanJs: function(){ window.webkit.messageHandlers.obd.postMessage({cmd:'stopScan'}); },
          connect: function(a){ window.webkit.messageHandlers.obd.postMessage({cmd:'connect', arg:String(a)}); },
          disconnect: function(){ window.webkit.messageHandlers.obd.postMessage({cmd:'disconnect'}); },
          send: function(s){ window.webkit.messageHandlers.obd.postMessage({cmd:'send', arg:String(s)}); },
          shareText: function(t){ window.webkit.messageHandlers.obd.postMessage({cmd:'share', arg:String(t)}); }
        };
        """
        cfg.userContentController.addUserScript(
            WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.add(self, name: "obd")
        web = WKWebView(frame: view.bounds, configuration: cfg)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - JS bridge in
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let cmd = body["cmd"] as? String else { return }
        let arg = body["arg"] as? String ?? ""
        switch cmd {
        case "scan": startScan()
        case "stopScan": central.stopScan()
        case "connect": connect(address: arg)
        case "disconnect":
            if let p = connected { central.cancelPeripheralConnection(p) }
            emit("disconnected", "已手动断开")
        case "send": send(arg)
        case "requestEnable":
            emit("error", "请在 iPhone 设置里打开蓝牙，并允许本 App 使用蓝牙")
        case "share":
            let vc = UIActivityViewController(activityItems: [arg], applicationActivities: nil)
            present(vc, animated: true)
        default: break
        }
    }

    // MARK: - events out (same protocol as Android v3)
    private func emit(_ type: String, _ payload: String) {
        let js = "window.__btEvent&&window.__btEvent(\(jsQuote(type)),\(jsQuote(payload)))"
        DispatchQueue.main.async { self.web.evaluateJavaScript(js, completionHandler: nil) }
    }
    private func emitJSON(_ type: String, _ obj: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: d, encoding: .utf8) { emit(type, s) }
    }
    private func jsQuote(_ s: String) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: [s]),
           let arr = String(data: d, encoding: .utf8) {
            return String(arr.dropFirst().dropLast())
        }
        return "\"\""
    }

    // MARK: - BLE
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .unauthorized {
            emit("error", "蓝牙权限被拒绝，请在设置里允许本 App 使用蓝牙")
        }
    }

    private func startScan() {
        guard central.state == .poweredOn else {
            emit("error", "蓝牙未打开，请先打开 iPhone 蓝牙并允许本 App 使用蓝牙")
            return
        }
        seen.removeAll()
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
            self?.central.stopScan()
            self?.emit("scanDone", "")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let addr = peripheral.identifier.uuidString
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let key = addr + "|" + name
        if seen.contains(key) { return }
        seen.insert(key)
        peripherals[addr] = peripheral
        emitJSON("device", ["name": name, "address": addr,
                            "rssi": RSSI.intValue, "bonded": false, "type": 2])
    }

    private func connect(address: String) {
        central.stopScan()
        if let old = connected { central.cancelPeripheralConnection(old) }
        guard let p = peripherals[address] else {
            emit("error", "设备不在列表里，请重新扫描再选 iCar Pro 2S")
            return
        }
        connected = p
        p.delegate = self
        emit("log", "正在连接 \(p.name ?? address) …")
        central.connect(p, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        emit("log", "BLE 已连接，正在发现服务…")
        bestWrite = nil; bestNotify = nil; writeChar = nil
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        emit("error", "BLE 连接失败。确认适配器插紧、点火打开，先关 Car Scanner，再选 iCar Pro 2S 重试。")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        if connected === peripheral { connected = nil; writeChar = nil }
        emit("disconnected", "蓝牙连接已断开（适配器休眠、车辆断电或超出距离）")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services, !services.isEmpty else {
            emit("error", "服务发现失败，可能选错设备。请选择 iCar Pro 2S（BLE 版）。")
            return
        }
        pendingServices = services.count
        emit("log", "发现服务：" + services.map { short($0.uuid) }.joined(separator: ","))
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let ss = short(service.uuid)
        for ch in service.characteristics ?? [] {
            let cs = short(ch.uuid)
            let props = ch.properties
            if props.contains(.write) || props.contains(.writeWithoutResponse) {
                var sc = 1
                if let i = knownW.firstIndex(of: cs) { sc += 10 - i }
                if ["fff0", "ffe0", "18f0", "ffe5"].contains(ss) { sc += 5 }
                if bestWrite == nil || sc > bestWrite!.2 { bestWrite = (ch, ss, sc) }
            }
            if props.contains(.notify) || props.contains(.indicate) {
                var sc = 1
                if let i = knownN.firstIndex(of: cs) { sc += 10 - i }
                if ["fff0", "ffe0", "18f0", "ffe5"].contains(ss) { sc += 5 }
                if bestNotify == nil || sc > bestNotify!.2 { bestNotify = (ch, ss, sc) }
            }
        }
        pendingServices -= 1
        guard pendingServices <= 0 else { return }
        guard let w = bestWrite, let n = bestNotify else {
            emit("error", "没找到 ELM327 读写特征，可能选错设备。请选择 iCar Pro 2S（BLE 版）。")
            return
        }
        writeChar = w.0
        peripheral.setNotifyValue(true, for: n.0)
        emitJSON("connected", [
            "name": peripheral.name ?? "", "address": peripheral.identifier.uuidString,
            "transport": "BLE GATT", "service": w.1,
            "write": short(w.0.uuid), "notify": short(n.0.uuid)])
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let v = characteristic.value, !v.isEmpty else { return }
        emit("data", String(decoding: v, as: UTF8.self))
    }

    private func send(_ text: String) {
        guard let p = connected, let ch = writeChar else {
            emit("error", "蓝牙未连接")
            return
        }
        let bytes = [UInt8](text.utf8)
        let type: CBCharacteristicWriteType =
            ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        var i = 0
        while i < bytes.count {
            let end = min(i + 20, bytes.count)
            p.writeValue(Data(bytes[i..<end]), for: ch, type: type)
            i = end
        }
    }

    private func short(_ uuid: CBUUID) -> String {
        let s = uuid.uuidString.lowercased()
        if s.count == 36, s.hasPrefix("0000"), s.hasSuffix("-0000-1000-8000-00805f9b34fb") {
            return String(s.dropFirst(4).prefix(4))
        }
        return s.replacingOccurrences(of: "-", with: "")
    }
}
