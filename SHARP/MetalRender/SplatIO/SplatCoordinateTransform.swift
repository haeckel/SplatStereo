import Foundation
import simd

/// Coordinate systems defined by the Niantic SPZ specification (16 named systems in 2 families).
/// Raw values match `spz::CoordinateSystem` and the `SPZ_ADOBE_coordinate_system` extension payload.
public enum SplatCoordinateSystem: UInt32, Sendable, CaseIterable {
    case unspecified = 0
    // Standard family (X=L/R, Y=D/U, Z=B/F)
    case ldb = 1  // Left Down Back
    case rdb = 2  // Right Down Back
    case lub = 3  // Left Up Back
    case rub = 4  // Right Up Back (SPZ default, OpenGL / Three.js)
    case ldf = 5  // Left Down Front
    case rdf = 6  // Right Down Front (PLY / OpenCV / SplatStereo internal)
    case luf = 7  // Left Up Front (GLB / glTF)
    case ruf = 8  // Right Up Front (Unity)
    // Rotated family (Y and Z swapped via 90-degree rotation about X)
    case lfd = 9  // Left Front Down
    case rfd = 10 // Right Front Down
    case lfu = 11 // Left Front Up
    case rfu = 12 // Right Front Up
    case lbd = 13 // Left Back Down
    case rbd = 14 // Right Back Down
    case lbu = 15 // Left Back Up
    case rbu = 16 // Right Back Up

    /// Resolves `.unspecified` to `.rub` (SPZ default).
    public var resolvedForSPZStorage: SplatCoordinateSystem {
        self == .unspecified ? .rub : self
    }
}

/// Converts positions, quaternions, and spherical harmonics (degrees 1–4) between any pair of
/// `SplatCoordinateSystem` conventions, matching `nianticlabs/spz` (`splat-types.h`).
public struct SplatCoordinateConverter: Sendable {
    public let flipP: SIMD3<Float>
    public let flipQ: SIMD3<Float>
    /// Per-coefficient sign flips for up to 24 higher-order SH coefficients (bands 1–4).
    public let flipSh: [Float]

    private enum CrossFamilyRotation: Sendable {
        case none
        case plusPiHalf(postFlipP: SIMD3<Float>, postFlipQ: SIMD3<Float>, postFlipSh: [Float])
        case minusPiHalf(preFlipP: SIMD3<Float>, preFlipQ: SIMD3<Float>, preFlipSh: [Float])
    }

    private let crossFamily: CrossFamilyRotation

    public var isIdentity: Bool {
        if case .none = crossFamily {
            return flipP == SIMD3<Float>(1, 1, 1)
                && flipQ == SIMD3<Float>(1, 1, 1)
        }
        return false
    }

    public init(from: SplatCoordinateSystem, to: SplatCoordinateSystem) {
        if from == .unspecified || to == .unspecified || from == to {
            self.flipP = SIMD3<Float>(1, 1, 1)
            self.flipQ = SIMD3<Float>(1, 1, 1)
            self.flipSh = [Float](repeating: 1.0, count: 24)
            self.crossFamily = .none
            return
        }

        let aNum = Int(from.rawValue) - 1
        let bNum = Int(to.rawValue) - 1
        let aRotated = ((aNum >> 3) & 1) != 0
        let bRotated = ((bNum >> 3) & 1) != 0

        if aRotated != bRotated {
            let innerFromRaw = aRotated ? (from.rawValue - 8) : (from.rawValue + 8)
            let innerFrom = SplatCoordinateSystem(rawValue: innerFromRaw) ?? .rub
            let inner = SplatCoordinateConverter(from: innerFrom, to: to)
            self.flipP = SIMD3<Float>(1, 1, 1)
            self.flipQ = SIMD3<Float>(1, 1, 1)
            self.flipSh = [Float](repeating: 1.0, count: 24)
            if aRotated {
                self.crossFamily = .minusPiHalf(
                    preFlipP: inner.flipP,
                    preFlipQ: inner.flipQ,
                    preFlipSh: inner.flipSh
                )
            } else {
                self.crossFamily = .plusPiHalf(
                    postFlipP: inner.flipP,
                    postFlipQ: inner.flipQ,
                    postFlipSh: inner.flipSh
                )
            }
            return
        }

        let xMatch = ((aNum >> 0) & 1) == ((bNum >> 0) & 1)
        let yMatch = ((aNum >> 1) & 1) == ((bNum >> 1) & 1)
        let zMatch = ((aNum >> 2) & 1) == ((bNum >> 2) & 1)

        let x: Float = xMatch ? 1.0 : -1.0
        let y: Float = yMatch ? 1.0 : -1.0
        let z: Float = zMatch ? 1.0 : -1.0

        self.flipP = SIMD3<Float>(x, y, z)
        self.flipQ = SIMD3<Float>(y * z, x * z, x * y)
        self.flipSh = [
            // Band 1 (3)
            y,          // 0
            z,          // 1
            x,          // 2
            // Band 2 (5)
            x * y,      // 3
            y * z,      // 4
            1.0,        // 5
            x * z,      // 6
            1.0,        // 7
            // Band 3 (7)
            y,          // 8
            x * y * z,  // 9
            y,          // 10
            z,          // 11
            x,          // 12
            z,          // 13
            x,          // 14
            // Band 4 (9)
            x * y,      // 15
            y * z,      // 16
            x * y,      // 17
            y * z,      // 18
            1.0,        // 19
            x * z,      // 20
            1.0,        // 21
            x * z,      // 22
            y           // 23
        ]
        self.crossFamily = .none
    }

    @inline(__always)
    public func convertPosition(_ p: SIMD3<Float>) -> SIMD3<Float> {
        switch crossFamily {
        case .none:
            return p * flipP
        case let .plusPiHalf(postFlipP, _, _):
            return SIMD3<Float>(p.x, -p.z, p.y) * postFlipP
        case let .minusPiHalf(preFlipP, _, _):
            let q = p * preFlipP
            return SIMD3<Float>(q.x, q.z, -q.y)
        }
    }

    /// Converts a quaternion stored as `(x, y, z, w)` in `SIMD4<Float>`.
    @inline(__always)
    public func convertQuaternionXYZW(_ q: SIMD4<Float>) -> SIMD4<Float> {
        let s: Float = 0.707106781186547524401 // sqrt(2) / 2
        switch crossFamily {
        case .none:
            return SIMD4<Float>(q.x * flipQ.x, q.y * flipQ.y, q.z * flipQ.z, q.w)
        case let .plusPiHalf(_, postFlipQ, _):
            let rx = s * (q.w + q.x)
            let ry = s * (q.y - q.z)
            let rz = s * (q.y + q.z)
            let rw = s * (q.w - q.x)
            return SIMD4<Float>(rx * postFlipQ.x, ry * postFlipQ.y, rz * postFlipQ.z, rw)
        case let .minusPiHalf(_, preFlipQ, _):
            let fx = q.x * preFlipQ.x
            let fy = q.y * preFlipQ.y
            let fz = q.z * preFlipQ.z
            let fw = q.w
            return SIMD4<Float>(s * (-fw + fx), s * (fy + fz), s * (-fy + fz), s * (fw + fx))
        }
    }

    @inline(__always)
    public func convertQuaternion(_ q: simd_quatf) -> simd_quatf {
        let v = convertQuaternionXYZW(q.vector)
        return simd_quatf(vector: v)
    }

    /// Converts single-channel higher-order SH coefficients in place.
    /// `coeffs` holds the `dimForDegree(shDegree)` coefficients for one color channel (bands 1..shDegree).
    public func convertSHChannelInPlace(_ coeffs: UnsafeMutableBufferPointer<Float>, shDegree: Int) {
        let count = coeffs.count
        guard shDegree > 0, count > 0 else { return }

        switch crossFamily {
        case .none:
            let limit = min(count, flipSh.count)
            for k in 0..<limit {
                coeffs[k] *= flipSh[k]
            }
        case let .plusPiHalf(_, _, postFlipSh):
            for band in 0..<min(shDegree, 4) {
                let start = band * (band + 2)
                let len = 2 * band + 3
                guard start + len <= count else { break }
                Self.rotateSHBandPlusPiHalf(coeffs.baseAddress!.advanced(by: start), band: band)
                for k in 0..<len {
                    coeffs[start + k] *= postFlipSh[start + k]
                }
            }
        case let .minusPiHalf(_, _, preFlipSh):
            for band in 0..<min(shDegree, 4) {
                let start = band * (band + 2)
                let len = 2 * band + 3
                guard start + len <= count else { break }
                for k in 0..<len {
                    coeffs[start + k] *= preFlipSh[start + k]
                }
                Self.rotateSHBandMinusPiHalf(coeffs.baseAddress!.advanced(by: start), band: band)
            }
        }
    }

    // MARK: - Analytic Wigner D-Matrices for R_x(±π/2)

    private static func rotateSHBandPlusPiHalf(_ p: UnsafeMutablePointer<Float>, band: Int) {
        switch band {
        case 0: // l = 1 (3 coeffs)
            let t0 = p[0], t1 = p[1], t2 = p[2]
            p[0] = t1
            p[1] = -t0
            p[2] = t2
        case 1: // l = 2 (5 coeffs)
            let s0 = p[0], s1 = p[1], s2 = p[2], s3 = p[3], s4 = p[4]
            let r3 = sqrtf(3.0)
            p[0] = s3
            p[1] = -s1
            p[2] = -0.5 * s2 - (r3 * 0.5) * s4
            p[3] = -s0
            p[4] = -(r3 * 0.5) * s2 + 0.5 * s4
        case 2: // l = 3 (7 coeffs)
            let s0 = p[0], s1 = p[1], s2 = p[2], s3 = p[3], s4 = p[4], s5 = p[5], s6 = p[6]
            let c58 = sqrtf(5.0 / 8.0)
            let c38 = sqrtf(3.0 / 8.0)
            let r15q = sqrtf(15.0) * 0.25
            p[0] = -c58 * s3 + c38 * s5
            p[1] = -s1
            p[2] = -c38 * s3 - c58 * s5
            p[3] = c58 * s0 + c38 * s2
            p[4] = -0.25 * s4 - r15q * s6
            p[5] = -c38 * s0 + c58 * s2
            p[6] = -r15q * s4 + 0.25 * s6
        case 3: // l = 4 (9 coeffs)
            let s0 = p[0], s1 = p[1], s2 = p[2], s3 = p[3], s4 = p[4]
            let s5 = p[5], s6 = p[6], s7 = p[7], s8 = p[8]
            let r2 = sqrtf(2.0), r5 = sqrtf(5.0), r7 = sqrtf(7.0), r14 = sqrtf(14.0), r35 = sqrtf(35.0)
            p[0] = -(r14 * 0.25) * s5 + (r2 * 0.25) * s7
            p[1] = -0.75 * s1 + (r7 * 0.25) * s3
            p[2] = -(r2 * 0.25) * s5 - (r14 * 0.25) * s7
            p[3] = (r7 * 0.25) * s1 + 0.75 * s3
            p[4] = 0.375 * s4 + (r5 * 0.25) * s6 + (r35 * 0.125) * s8
            p[5] = (r14 * 0.25) * s0 + (r2 * 0.25) * s2
            p[6] = (r5 * 0.25) * s4 + 0.5 * s6 - (r7 * 0.25) * s8
            p[7] = -(r2 * 0.25) * s0 + (r14 * 0.25) * s2
            p[8] = (r35 * 0.125) * s4 - (r7 * 0.25) * s6 + 0.125 * s8
        default:
            break
        }
    }

    private static func rotateSHBandMinusPiHalf(_ p: UnsafeMutablePointer<Float>, band: Int) {
        switch band {
        case 0: // l = 1 (3 coeffs)
            let t0 = p[0], t1 = p[1], t2 = p[2]
            p[0] = -t1
            p[1] = t0
            p[2] = t2
        case 1: // l = 2 (5 coeffs)
            let s0 = p[0], s1 = p[1], s2 = p[2], s3 = p[3], s4 = p[4]
            let r3 = sqrtf(3.0)
            p[0] = -s3
            p[1] = -s1
            p[2] = -0.5 * s2 - (r3 * 0.5) * s4
            p[3] = s0
            p[4] = -(r3 * 0.5) * s2 + 0.5 * s4
        case 2: // l = 3 (7 coeffs)
            let s0 = p[0], s1 = p[1], s2 = p[2], s3 = p[3], s4 = p[4], s5 = p[5], s6 = p[6]
            let c58 = sqrtf(5.0 / 8.0)
            let c38 = sqrtf(3.0 / 8.0)
            let r15q = sqrtf(15.0) * 0.25
            p[0] = c58 * s3 - c38 * s5
            p[1] = -s1
            p[2] = c38 * s3 + c58 * s5
            p[3] = -c58 * s0 - c38 * s2
            p[4] = -0.25 * s4 - r15q * s6
            p[5] = c38 * s0 - c58 * s2
            p[6] = -r15q * s4 + 0.25 * s6
        case 3: // l = 4 (9 coeffs)
            let s0 = p[0], s1 = p[1], s2 = p[2], s3 = p[3], s4 = p[4]
            let s5 = p[5], s6 = p[6], s7 = p[7], s8 = p[8]
            let r2 = sqrtf(2.0), r5 = sqrtf(5.0), r7 = sqrtf(7.0), r14 = sqrtf(14.0), r35 = sqrtf(35.0)
            p[0] = (r14 * 0.25) * s5 - (r2 * 0.25) * s7
            p[1] = -0.75 * s1 + (r7 * 0.25) * s3
            p[2] = (r2 * 0.25) * s5 + (r14 * 0.25) * s7
            p[3] = (r7 * 0.25) * s1 + 0.75 * s3
            p[4] = 0.375 * s4 + (r5 * 0.25) * s6 + (r35 * 0.125) * s8
            p[5] = -(r14 * 0.25) * s0 - (r2 * 0.25) * s2
            p[6] = (r5 * 0.25) * s4 + 0.5 * s6 - (r7 * 0.25) * s8
            p[7] = (r2 * 0.25) * s0 - (r14 * 0.25) * s2
            p[8] = (r35 * 0.125) * s4 - (r7 * 0.25) * s6 + 0.125 * s8
        default:
            break
        }
    }
}
