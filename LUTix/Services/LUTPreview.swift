import UIKit

/// LUT 预览用的内置测试图：天空渐变 + 草地 + 肤色块 + 灰阶条，
/// 把 LUT 套上去一眼就能看出它的色调走向（卡片里的小预览图就用它生成）
enum LUTPreview {
    /// 160×100 测试图（主线程调用，UIKit 画图只能在主线程跑）
    static func testImage() -> UIImage {
        let size = CGSize(width: 160, height: 100)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            // 天空：上蓝下暖
            let skyColors = [
                UIColor(red: 0.44, green: 0.66, blue: 0.86, alpha: 1).cgColor,
                UIColor(red: 0.95, green: 0.85, blue: 0.65, alpha: 1).cgColor,
            ] as CFArray
            if let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: skyColors, locations: [0, 1]) {
                cg.drawLinearGradient(sky, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 55), options: [])
            }
            // 地面三块：绿地、肤色、灰阶
            cg.setFillColor(UIColor(red: 0.25, green: 0.48, blue: 0.20, alpha: 1).cgColor)
            cg.fill(CGRect(x: 0, y: 55, width: 53, height: 45))
            cg.setFillColor(UIColor(red: 0.90, green: 0.70, blue: 0.54, alpha: 1).cgColor)
            cg.fill(CGRect(x: 53, y: 55, width: 54, height: 45))
            let grays: [CGFloat] = [0.10, 0.30, 0.50, 0.70, 0.90]
            for (i, g) in grays.enumerated() {
                cg.setFillColor(UIColor(white: g, alpha: 1).cgColor)
                cg.fill(CGRect(x: 107 + i * 11, y: 55, width: 11, height: 45))
            }
        }
    }
}
