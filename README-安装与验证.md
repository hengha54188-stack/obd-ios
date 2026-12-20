# iOS 版 OBD（免费侧载）2026-12-20

做法明说：原 OBD 面板整页（17 模块，与安卓 v3 同一份 index.html）装入 iOS WKWebView 壳，
原生 Swift CoreBluetooth 桥接冒充安卓版 window.Android 接口（scan/connect/send/disconnect），
事件经 window.__btEvent 回传，协议与安卓 v3 完全一致。不是重写原生界面。
BLE 直连 Vgate iCar Pro 2S（fff0 服务、fff2 写、fff1 通知优先，另含 ffe0/18f0 等常见 ELM327 特征评分兜底）。
iOS 不支持经典蓝牙 SPP，适配器必须是 BLE 版（iCar Pro 2S 是）。

## 当前卡点（缺皇上授权一步）
工程和 GitHub Actions workflow 已备好，但本机 gh 未登录皇上 GitHub 账号，
且公开仓库会公开面板代码，未经皇上明确同意不擅自建仓推送。
皇上只需点头：同意建公开仓库 obd-ios 并推送编译。
编译走 GitHub Actions macos-14 runner（公开仓库免费），产出未签名 IPA，
在仓库 Actions 页下载 artifact「OBD-iOS-unsigned-ipa」。

## 安装步骤（中文一步一句，拿到 IPA 后）
1. 电脑装 AltStore 或 SideStore（免费），iPhone 用数据线连电脑。
2. 用自己的 Apple ID 登录 AltStore/SideStore（不要把密码发聊天）。
3. 把 OBD-iOS-unsigned.ipa 拖进 AltStore/SideStore 安装。
4. iPhone 设置→通用→VPN与设备管理，信任自己的开发者证书。
5. 打开 App，允许蓝牙权限。
6. 先关掉 Car Scanner 等 OBD App（会占用适配器）。
7. 适配器插紧 OBD 口，车辆点火打开。
8. App 里点连接，列表选 iCar Pro 2S。
9. 看数据流转速/水温是否跳动，跳动即真连上。
注意：免费侧载 7 天过期，过期用 AltStore/SideStore 刷新重签；
免费 Apple ID 同时最多装 3 个侧载 App。

## 验证记录
- 面板 index.html 与安卓 v3 assets 同源（333927 字节），17 模块原样。
- 蓝牙垫片模拟全流程通过（Node 模拟）：扫描→选 iCar Pro 2S→连接→fff0 服务→
  fff2 写 010C→fff1 通知收 410C1AF8，PASS。
- Info.plist 含 NSBluetoothAlwaysUsageDescription，plist 解析通过。
- 未测：Xcode 真编译（等 GitHub Actions）、真机安装、连 iCar Pro 2S 实车。
  无 Mac 无真机无车，编译和实车都需下一步验证，不要当已通。
