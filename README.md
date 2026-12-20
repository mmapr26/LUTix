# LUTix — LUMIX GX9 传图（iOS）

对标 Lumitrol（hadim/lumitrol，Android，GPLv3）功能清单的 iOS 实现，另加实时上传与指定相册。
当前版本 1.3（build 4）。

## 功能

| 功能 | 说明 |
|---|---|
| 📷 相机连接 | WiFi 连接 GX9（cam.cgi 协议握手，相机屏确认）；断线后热点回来自动重连（退避重试最多 5 次，手动断开不重连） |
| 🗂 浏览下载 | UPnP ContentDirectory 浏览相机存储，缩略图网格（内存+磁盘缓存），JPG / RAW(.rw2) / 视频(mp4/mov) 单张与批量下载，流式落盘带进度与速度、可取消 |
| ⚡ 实时上传 | 开启后新拍的 JPG 自动传到手机存指定相册（同名 RAW 配对一并传，视频不自动传）；开启时记基线只传新拍的，去重持久化，断线重连/回前台自动补传，App 后台暂停 |
| 🖼 指定相册 | 「我的」页选择已有相册或新建（默认「GX9」），所有保存入口统一进该相册；权限不足时明确提示并兜底存「最近项目」或 App 文件夹，不丢图。JPG 保存原始文件保 EXIF，不重编码 |

## 安装（AltStore）

1. Mac 上开 AltServer，iPhone 与 Mac 连同一个 Wi-Fi
2. 打开 iPhone 上的 AltStore，点左上角「+」导入 LUTix IPA 覆盖安装（数据保留）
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
3. 回到 App「浏览」页点**连接相机**，相机屏幕弹确认选「是」
4. 拍完的照片在「浏览」页可直接下载；开启「实时上传」后新拍的自动传

## 已知限制

- **RAW（.RW2）解码待真机验证**：下载原文件存相册已实现；浏览详情预览靠 iOS 的 RAW 解码（CIRAWFilter），GX9 的 RW2 能否解开需真机确认，解不了会明确提示、看同名 JPG
- **实时上传模式切换待真机验证**：读卡需相机切播放模式，传图时相机拍摄可能短暂受影响，传完自动切回拍摄模式；App 切后台/锁屏暂停，回前台补传
- 指定相册需要「所有照片」权限；只给「仅添加」时照片先存「最近项目」

## 与 Lumitrol 的差异

- 本项目为 iOS 原生实现，功能对应：连接 / 浏览 / 下载 / 实时上传
- 新增：实时上传、指定相册（Lumitrol 没有）
- 删除项：删除卡内文件（故意不做，防误删）
