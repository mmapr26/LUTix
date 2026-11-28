import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

enum ImageRenderer {
    /// 工作色彩空间用 sRGB，LUT 在 gamma 空间套用，与桌面调色软件结果一致
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
    ])

    /// UIImage.Orientation → EXIF 方向值（1–8），供 CIImage.oriented 用
    static func exifOrientation(of o: UIImage.Orientation) -> Int32 {
        switch o {
        case .up: return 1
        case .upMirrored: return 2
        case .down: return 3
        case .downMirrored: return 4
        case .leftMirrored: return 5
        case .left: return 8
        case .rightMirrored: return 7
        case .right: return 6
        @unknown default: return 1
        }
    }

    /// 套用 LUT 并按强度混合；maxPixel 用于预览降采样（省内存），导出时传大值保全分辨率
    static func gradedImage(source: UIImage, lut: CubeLUT?, intensity: Double, maxPixel: CGFloat = 2400) -> UIImage? {
        // 方向在 CI 管线里扶正（Core Image 线程安全）：竖拍照片不扶正的话调完色导出会横过来。
        // 之前用 UIGraphicsImageRenderer 重绘扶正，那是 UIKit 画图，只能在主线程跑；
        // 渲染在后台线程跑，滑杆一拖就并发画图闪退，竖拍原图还会画出多倍像素位图。
        guard let cg = source.cgImage else { return nil }
        var ci = CIImage(cgImage: cg).oriented(forExifOrientation: exifOrientation(of: source.imageOrientation))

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
    /// 用 Core Image 扶正（线程安全）：UIGraphicsImageRenderer 是 UIKit 画图，
    /// 只能在主线程跑，在后台线程（渲染/缩略图）里调用会闪退；默认 scale 还是 3 倍，
    /// 20MP 竖拍照片会画出 9 倍像素位图。CI 扶正按原图像素出图，不爆内存。
    func normalized() -> UIImage {
        guard imageOrientation != .up, let cg = cgImage else { return self }
        let ci = CIImage(cgImage: cg).oriented(forExifOrientation: ImageRenderer.exifOrientation(of: imageOrientation))
        guard let out = ImageRenderer.context.createCGImage(ci, from: ci.extent) else { return self }
        return UIImage(cgImage: out)
    }

    /// 缩略图：取原始像素（cgImage 不带方向），按原图的 EXIF 方向扶正
    static func thumbnail(data: Data, exifOrientation: Int) -> UIImage? {
        guard let cg = UIImage(data: data)?.cgImage else { return nil }
        let oriented = UIImage(cgImage: cg, scale: 1, orientation: orientation(fromExif: exifOrientation))
        return oriented.normalized()
    }
}
