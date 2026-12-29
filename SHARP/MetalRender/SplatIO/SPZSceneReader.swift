import Foundation

/// `SplatSceneReader` implementation for `.spz` files (SPZ v4 ZSTD and legacy v1–v3 Gzip).
public final class SPZSceneReader: SplatSceneReader {
    private enum Source {
        case url(URL)
        case data(Data)
    }

    private let source: Source
    private let options: SPZDecodeOptions

    public init(_ url: URL, options: SPZDecodeOptions = SPZDecodeOptions()) throws {
        self.source = .url(url)
        self.options = options
    }

    public init(_ data: Data, options: SPZDecodeOptions = SPZDecodeOptions()) {
        self.source = .data(data)
        self.options = options
    }

    public func read() async throws -> AsyncThrowingStream<[SplatPoint], Swift.Error> {
        let source = self.source
        let options = self.options

        return AsyncThrowingStream { continuation in
            Task.detached(priority: .userInitiated) {
                do {
                    let rawData: Data
                    switch source {
                    case let .url(url):
                        rawData = try Data(contentsOf: url, options: .mappedIfSafe)
                    case let .data(data):
                        rawData = data
                    }
                    let points = try SPZCodec.decode(rawData, options: options)
                    let batchSize = 65_536
                    var offset = 0
                    while offset < points.count {
                        if Task.isCancelled { break }
                        let end = min(offset + batchSize, points.count)
                        continuation.yield(Array(points[offset..<end]))
                        offset = end
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}
