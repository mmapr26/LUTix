import Foundation

/// .cube 3D LUT 解析与 CIColorCube 数据构建
///
/// CIColorCube 的数据要求（Apple 官方规范）：
/// - 32 位浮点 RGBA，逐格排列
/// - R 索引变化最快，其次 G，最后 B —— 与 .cube 文件的行序一致，可线性转换
struct CubeLUT: Identifiable {
    let id = UUID()
    let name: String
    let dimension: Int
    let cubeData: Data

    enum LUTError: LocalizedError {
        case notACube
        case oneDimensional
        case badData(expected: Int, got: Int)

        var errorDescription: String? {
            switch self {
            case .notACube:
                return "不是有效的 .cube 文件（未找到 LUT_3D_SIZE）"
            case .oneDimensional:
                return "暂不支持一维 LUT（LUT_1D_SIZE），请使用 3D LUT"
            case .badData(let expected, let got):
                return "LUT 数据不完整：应为 \(expected) 组 RGB，实际读到 \(got) 组"
            }
        }
    }

    static func load(data: Data, name: String) throws -> CubeLUT {
        guard
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .ascii)
        else { throw LUTError.notACube }

        var dim = 0
        var title = ""
        var rgb: [Float] = []
        rgb.reserveCapacity(33 * 33 * 33 * 3)

        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("TITLE") {
                title = String(line.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }
            if line.hasPrefix("LUT_1D_SIZE") { throw LUTError.oneDimensional }
            if line.hasPrefix("LUT_3D_SIZE") {
                dim = Int(line.split(separator: " ").last ?? "") ?? 0
                continue
            }
            if line.hasPrefix("DOMAIN") || line.hasPrefix("LUT_3D_INPUT_RANGE") || line.hasPrefix("LUT_1D_INPUT_RANGE") {
                continue
            }
            let cleaned = line.replacingOccurrences(of: ",", with: " ")
            let parts = cleaned.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                rgb.append(r)
                rgb.append(g)
                rgb.append(b)
            }
        }

        guard dim >= 2 else { throw LUTError.notACube }
        let expected = dim * dim * dim
        guard rgb.count == expected * 3 else {
            throw LUTError.badData(expected: expected, got: rgb.count / 3)
        }

        // CIColorCube 上限 64，超出时重采样到 33
        var n = dim
        var values = rgb
        if dim > 64 {
            n = 33
            values = resample(rgb, from: dim, to: n)
        }
        return CubeLUT(name: title.isEmpty ? name : title,
                       dimension: n,
                       cubeData: buildData(values: values, dim: n))
    }

    /// 逐格 RGBA，R 最快，alpha = 1
    private static func buildData(values: [Float], dim: Int) -> Data {
        var floats = [Float](repeating: 0, count: dim * dim * dim * 4)
        for i in 0..<(dim * dim * dim) {
            floats[i * 4 + 0] = min(max(values[i * 3 + 0], 0), 1)
            floats[i * 4 + 1] = min(max(values[i * 3 + 1], 0), 1)
            floats[i * 4 + 2] = min(max(values[i * 3 + 2], 0), 1)
            floats[i * 4 + 3] = 1.0
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// 三线性插值重采样（源数据按 R 最快排列）
    private static func resample(_ src: [Float], from n0: Int, to n1: Int) -> [Float] {
        let last = Float(n0 - 1)

        func val(_ r: Int, _ g: Int, _ b: Int, _ ch: Int) -> Float {
            src[((b * n0 + g) * n0 + r) * 3 + ch]
        }
        func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

        func sample(_ fr: Float, _ fg: Float, _ fb: Float) -> (Float, Float, Float) {
            let r = min(max(fr, 0), last), g = min(max(fg, 0), last), b = min(max(fb, 0), last)
            let r0 = Int(r), g0 = Int(g), b0 = Int(b)
            let r1 = min(r0 + 1, n0 - 1), g1 = min(g0 + 1, n0 - 1), b1 = min(b0 + 1, n0 - 1)
            let dr = r - Float(r0), dg = g - Float(g0), db = b - Float(b0)
            var out: [Float] = [0, 0, 0]
            for ch in 0..<3 {
                let c00 = lerp(val(r0, g0, b0, ch), val(r1, g0, b0, ch), dr)
                let c10 = lerp(val(r0, g1, b0, ch), val(r1, g1, b0, ch), dr)
                let c01 = lerp(val(r0, g0, b1, ch), val(r1, g0, b1, ch), dr)
                let c11 = lerp(val(r0, g1, b1, ch), val(r1, g1, b1, ch), dr)
                out[ch] = lerp(lerp(c00, c10, dg), lerp(c01, c11, dg), db)
            }
            return (out[0], out[1], out[2])
        }

        var result = [Float](repeating: 0, count: n1 * n1 * n1 * 3)
        var idx = 0
        for b in 0..<n1 {
            for g in 0..<n1 {
                for r in 0..<n1 {
                    let s = sample(Float(r) / Float(n1 - 1) * last,
                                   Float(g) / Float(n1 - 1) * last,
                                   Float(b) / Float(n1 - 1) * last)
                    result[idx] = s.0
                    result[idx + 1] = s.1
                    result[idx + 2] = s.2
                    idx += 3
                }
            }
        }
        return result
    }
}
