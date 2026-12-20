import Foundation
import UIKit
import CoreImage

/// v13：RAW（松下 .RW2）预览/调色解码尝试。
///
/// 先试 UIImage 直接解（系统支持的 RAW 类型能出图），再试 CIRAWFilter。
/// GX9 的 RW2 能不能被 iOS 解码要真机验证；解不了返回 nil，
/// 调用方显示占位/明确提示，但原文件下载存相册不受影响。
enum RawDecoder {
    static func decode(data: Data) -> UIImage? {
        if let img = UIImage(data: data), img.cgImage != nil {
            return img
        }
        guard let filter = CIRAWFilter(imageData: data, options: nil),
              let output = filter.outputImage else { return nil }
        return render(output)
    }

    static func decode(fileURL: URL) -> UIImage? {
        if let img = UIImage(contentsOfFile: fileURL.path), img.cgImage != nil {
            return img
        }
        guard let filter = CIRAWFilter(imageURL: fileURL, options: nil),
              let output = filter.outputImage else { return nil }
        return render(output)
    }

    private static func render(_ ci: CIImage) -> UIImage? {
        guard let cg = ImageRenderer.context.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
