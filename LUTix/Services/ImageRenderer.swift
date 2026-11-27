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
        guard var ci = CIImage(image: source) else { return nil }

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
