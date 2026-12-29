import Foundation

public class AutodetectSceneReader: SplatSceneReader {
    public enum Error: Swift.Error {
        case cannotDetermineFormat
    }

    private let url: URL

    public init(_ url: URL) throws {
        self.url = url
    }

    public func read() async throws -> AsyncThrowingStream<[SplatPoint], Swift.Error> {
        let format = SplatFileFormat(for: url) ?? Self.detectFormatByMagic(at: url)
        let reader: SplatSceneReader =
        switch format {
        case .ply: try SplatPLYSceneReader(url)
        case .dotSplat: try DotSplatSceneReader(url)
        case .spz: try SPZSceneReader(url)
        case .glb, .gltf: try GLTFGaussianSplatReader(url)
        case .none: throw Error.cannotDetermineFormat
        }

        return try await reader.read()
    }

    private static func detectFormatByMagic(at url: URL) -> SplatFileFormat? {
        guard url.isFileURL,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 4), prefix.count >= 2 else {
            return nil
        }
        if prefix.count >= 4 {
            let magicLE = UInt32(prefix[0])
                | (UInt32(prefix[1]) << 8)
                | (UInt32(prefix[2]) << 16)
                | (UInt32(prefix[3]) << 24)
            if magicLE == GLTFGaussianSplatConstants.glbMagic {
                return .glb
            }
            if magicLE == SPZConstants.magic {
                return .spz
            }
        }
        if prefix[0] == 0x1F && prefix[1] == 0x8B {
            return .spz
        }
        return nil
    }
}
