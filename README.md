# LUTix — LUMIX GX9 遥控 + 传图 + LUT 调色（iOS）

对标 Lumitrol（hadim/lumitrol，Android，GPLv3）功能清单的 iOS 实现，另加 LUT 调色与实时上传。
当前版本 1.2（build 3）。

## 功能

| 功能 | 说明 |
|---|---|
| 🎨 LUT 调色 | 导入 `.cube` LUT（支持 2–65 维，>64 自动重采样）、强度滑杆、按住对比原图、全分辨率导出存指定相册；单张调色（无批量套 LUT） |
| 📁 读卡器选图 | 「文件 / SD卡」按钮走系统文件选择器，插读卡器可直接读 SD 卡里的 JPG / RW2 |
| 📷 相机遥控 | WiFi 连接 GX9（cam.cgi 协议）、拍照、录像、ISO / 曝光补偿 / 光圈调整；断线后热点回来自动重连（退避重试最多 5 次，手动断开不重连） |
| 🖥 实时取景 | UDP MJPEG 流接收显示，点画面触发相机触屏对焦 |
| 🗂 浏览下载 | UPnP ContentDirectory 浏览相机存储，缩略图网格（内存+磁盘缓存），JPG / RAW(.rw2) / 视频(mp4/mov) 单张与批量下载，流式落盘带进度与速度、可取消 |
| ⚡ 实时上传 | 开启后新拍的 JPG 自动传到手机存指定相册（同名 RAW 配对一并传，视频不自动传）；开启时记基线只传新拍的，去重持久化，断线重连/回前台自动补传，录像中与 App 后台暂停 |
| 🖼 指定相册 | 「我的」页选择已有相册或新建（默认「GX9」），所有保存入口统一进该相册；权限不足时明确提示并兜底存「最近项目」或 App 文件夹，不丢图。JPG 保存原始文件保 EXIF，不重编码 |

## 安装（AltStore）

1. Mac 上开 AltServer，iPhone 与 Mac 连同一个 Wi-Fi
2. 打开 iPhone 上的 AltStore，点左上角「+」导入 LUTix IPA 覆盖安装（数据与 LUT 库保留）
3. 免费签名 7 天到期，同一 Wi-Fi 下 AltStore 自动续期
4. 免费 Apple ID 只有 3 个名额（AltStore + LUTix + 其他自制 App 刚好占满时需先删掉不用的）

## 云端构建（本机没有 Xcode 时的替代路线）

GitHub Actions 的 macOS 服务器自带 Xcode，push 到 main 自动触发：

1. workflow 编译免签名 IPA 并上传 artifact（`LUTix-unsigned-ipa`，保留 30 天）
2. 编译成功后自动发布到 https://mmapr26.github.io/lutix/LUTix-v13.ipa
   并更新 https://mmapr26.github.io/lutix/version.json（App 内检查更新读它）
   ——需要仓库 Secret `GH_PAGES_TOKEN`；发布失败不影响编译结果，artifact 里仍有包
3. 编译失败时把构建日志尾部发布到 https://mmapr26.github.io/lutix/build-failure.log 便于排查

## 相机连接步骤

1. 相机菜单 → 设置 → WiFi → WiFi 功能 → 新连接 → **遥控拍摄和查看**
2. 手机「设置 → WLAN」连接相机热点 **GX9-XXXXXX**（提示无互联网时选「仍然连接」）
3. 回到 App「遥控」页点**连接相机**，相机屏幕弹确认选「是」
4. 拍完的照片在「浏览」页可直接下载；开启「实时上传」后新拍的自动传

## 已知限制

- **RAW（.RW2）解码待真机验证**：下载原文件存相册已实现；预览/套 LUT 靠 iOS 的 RAW 解码（CIRAWFilter），GX9 的 RW2 能否解开需真机确认，解不了会明确提示、用同名 JPG 调色
- **实时上传模式切换待真机验证**：读卡需相机切播放模式，传图时取景可能短暂中断，传完自动切回拍摄模式；App 切后台/锁屏暂停，回前台补传
- 实时取景触屏对焦的坐标按 640×360 估算，若实机对焦点偏移，改 `RemoteView.swift` 里 `handleTapFocus` 的系数即可
- 实时取景 UDP 组帧协议来自社区逆向，若画面花屏属于分片边界问题，可以反馈调整偏移量
- 光圈/ISO/EV 需相机处于 A/M 档且未进菜单，无效时相机返回 err_reject（日志页可见）
- GX9 无 V-Log，**调色 LUT 请选「直接用于照片」的类型**，V-Log 还原类 LUT 套上去颜色会全错
- 指定相册需要「所有照片」权限；只给「仅添加」时照片先存「最近项目」

## 与 Lumitrol 的差异

- Lumitrol 仅安卓；本项目为 iOS 原生实现，功能对应：连接 / 拍照 / 录像 / 实时取景 / 触屏对焦 / 浏览 / 下载
- 新增：LUT 调色全流程、实时上传、指定相册（Lumitrol 没有）
- 删除项：删除卡内文件（故意不做，防误删）
