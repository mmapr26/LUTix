import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

enum ImageRenderer {
    /// 工作色彩空间用 sRGB，LUT 在 gamma 空间套用，与桌面调色软件结果一致
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
    ])

    /// 套用 LUT 并按强度混合；maxPixel 用于预览降采样（省内存），导出时传大值保全分辨率
    static func gradedImage(source: UIImage, lut: CubeLUT?, intensity: Double, maxPixel: CGFloat = 2400) -> UIImage? {
        // 先把方向扶正：UIImage 的 orientation 只在显示时生效，CIImage(image:) 会丢掉它，
        // 竖拍照片不扶正的话调完色导出会横过来
        let upright = source.normalized()
        guard var ci = CIImage(image: upright) else { return nil }

        let scale = min(1, maxPixel / max(ci.extent.width, ci.extent.height))
        if scale < 1 {
            let f = CIFilter.lanczosScaleTransform()
            f.inputImage = ci
            f.scale = Float(scale)
            ci = f.outputImage ?? ci
        }
        let base = ci

        if let lut = lut {
            var out = base.applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": Float(lut.dimension),
                "inputCubeData": lut.cubeData
            ])
            let k = CGFloat(min(max(intensity, 0), 1))
            if k < 0.999 {
                // 强度 = 按 alpha 混合回原图
                out = out.applyingFilter("CIColorMatrix", parameters: [
                    "inputAlphaVector": CIVector(x: 0, y: 0, z: 0, w: k)
                ]).composited(over: base)
            }
            ci = out
        }

        guard let cg = context.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

extension UIImage {
    /// EXIF 方向值（1–8）转 UIImage.Orientation
    static func orientation(fromExif value: Int) -> UIImage.Orientation {
        switch value {
        case 2: return .upMirrored
        case 3: return .down
        case 4: return .downMirrored
        case 5: return .leftMirrored
        case 6: return .right
        case 7: return .rightMirrored
        case 8: return .left
        default: return .up
        }
    }

    /// 把方向扶正成 .up（重绘一张）。
    /// 注意：UIGraphicsImageRenderer 默认用屏幕 scale（iPhone 上是 3 倍），
    /// 20MP 的竖拍照片会画出 9 倍像素的位图（几百 MB），直接被系统杀掉闪退；
    /// 这里强制 scale = 1，只按原图像素画一张。
    func normalized() -> UIImage {
        guard imageOrientation != .up else { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 缩略图：取原始像素（cgImage 不带方向），按原图的 EXIF 方向扶正
    static func thumbnail(data: Data, exifOrientation: Int) -> UIImage? {
        guard let cg = UIImage(data: data)?.cgImage else { return nil }
        let oriented = UIImage(cgImage: cg, scale: 1, orientation: orientation(fromExif: exifOrientation))
        return oriented.normalized()
    }
}
