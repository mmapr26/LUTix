# LUTix — LUMIX GX9 遥控 + LUT 调色（iOS）

对标 Lumitrol（hadim/lumitrol，Android，GPLv3）功能清单的 iOS 实现，另加 LUT 调色。

## 功能

| 功能 | 说明 |
|---|---|
| 🎨 LUT 调色 | 导入 `.cube` LUT（支持 2–65 维，>64 自动重采样）、强度滑杆、按住对比原图、全分辨率导出存相册 |
| 📁 读卡器选图 | 「文件 / SD卡」按钮走系统文件选择器，插读卡器可直接读 SD 卡里的 JPG |
| 📷 相机遥控 | WiFi 连接 GX9（cam.cgi 协议）、拍照、录像、ISO / 曝光补偿 / 光圈调整 |
| 🖥 实时取景 | UDP MJPEG 流接收显示，点画面触发相机触屏对焦 |
| 🗂 浏览下载 | UPnP ContentDirectory 浏览相机存储，缩略图网格，JPG 一键存相册 |

## 构建（需要一台装了 Xcode 16+ 的 Mac）

1. 双击打开 `LUTix.xcodeproj`
2. 选中 LUTix target → Signing & Capabilities → 勾选 Automatically manage signing，Team 选你的 Apple ID（免费个人账号即可真机调试）
3. iPhone 用数据线连接，在手机上信任开发者证书（设置 → 通用 → VPN与设备管理）
4. Xcode 里选择你的 iPhone → Run ▶️

无需任何第三方依赖，纯 SwiftUI + Core Image + Network。

## 云端构建（本机没有 Xcode 时的替代路线）

GitHub Actions 的 macOS 服务器自带 Xcode 16.4，本机什么都不用装：

1. 把整个工程传到 GitHub 仓库（含 `.github/workflows/build.yml`）
2. 仓库 → Actions → 选「Build LUTix (unsigned ipa)」→ Run workflow
3. 跑完在 Artifacts 下载 `LUTix-unsigned-ipa`，解压得到未签名 ipa
4. 本机装 [Sideloadly](https://sideloadly.io)（免费，不需要 Xcode）：
   - iPhone 数据线连接并信任
   - 把 ipa 拖进 Sideloadly，填 Apple ID + **App 专用密码**（在 account.apple.com → 登录与安全 → App 专用密码生成）
   - Start，等签名完成即装进手机
5. 注意：iPhone 需开启**开发者模式**（设置 → 隐私与安全性 → 开发者模式）；免费账号签名 **7 天有效**，到期重新拖一次即可

## 相机连接步骤

1. 相机菜单 → 设置 → WiFi → WiFi 功能 → 新连接 → **遥控拍摄和查看**
2. 手机「设置 → WLAN」连接相机热点 **GX9-XXXXXX**（提示无互联网时选「仍然连接」）
3. 回到 App「遥控」页点**连接相机**
4. 拍完的照片切到「浏览」页即可下载

## 已知限制（v1.0）

- **RAW（.RW2）不支持调色**——浏览器/Core Image 解不了松下 RAW，请用 JPG（相机设 RAW+JPG 取 JPG）
- 实时取景触屏对焦的坐标按 640×360 估算，若实机对焦点偏移，改 `RemoteView.swift` 里 `handleTapFocus` 的系数即可
- 实时取景 UDP 组帧协议来自社区逆向，若画面花屏属于分片边界问题，可以反馈调整偏移量
- 光圈/ISO/EV 需相机处于 A/M 档且未进菜单，无效时相机返回 err_reject（日志页可见）
- GX9 无 V-Log，**调色 LUT 请选「直接用于照片」的类型**，V-Log 还原类 LUT 套上去颜色会全错

## 与 Lumitrol 的差异

- Lumitrol 仅安卓；本项目为 iOS 原生实现，功能对应：连接 / 拍照 / 录像 / 实时取景 / 触屏对焦 / 浏览 / 下载
- 新增：LUT 调色全流程（Lumitrol 没有）
- 删除项：删除卡内文件（故意不做，防误删）
