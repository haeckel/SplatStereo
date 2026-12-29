import Foundation

/// Writes `[SplatPoint]` scenes to `.spz` (SPZ v4 ZSTD multi-stream by default).
public enum SPZSceneWriter {
    public static func encode(
        _ points: [SplatPoint],
        options: SPZEncodeOptions = SPZEncodeOptions()
    ) throws -> Data {
        try SPZCodec.encode(points, options: options)
    }

    public static func write(
        _ points: [SplatPoint],
        to url: URL,
        options: SPZEncodeOptions = SPZEncodeOptions()
    ) throws {
        let data = try encode(points, options: options)
        try data.write(to: url, options: .atomic)
    }
}
