import Foundation

/// What the FCC's National Broadband Map claims for a cell (2 bits in tiles).
public enum FCCClaim: UInt8, Sendable, Codable, CaseIterable {
    case none = 0
    case outdoorOnly = 1
    case inVehicleLTE = 2
    case inVehicle5G = 3

    public var label: String {
        switch self {
        case .none: return "No claimed coverage"
        case .outdoorOnly: return "Outdoor only"
        case .inVehicleLTE: return "LTE in vehicle"
        case .inVehicle5G: return "5G in vehicle"
        }
    }
}

public enum CoverageState: String, Sendable, Codable, CaseIterable {
    case good, spotty, dead, unknown
}

public struct CoverageEstimate: Sendable, Equatable {
    /// Estimated probability that a connection works here.
    public var probability: Double
    public var state: CoverageState
    /// Effective number of real passes behind the estimate (crowd + weighted own).
    public var passes: Double
    public var claim: FCCClaim?
    public var rttMs: Double?

    public static let unknown = CoverageEstimate(probability: 0.5, state: .unknown, passes: 0, claim: nil, rttMs: nil)
}

/// Beta-prior coverage model shared with the server and map UI (docs/API.md).
public struct CoverageModel: Sendable, Equatable {
    public var ownWeight = 1.5
    public var deadBelow = 0.35
    public var spottyBelow = 0.70
    public var slowRttMs = Double(ProbeOutcome.slowThresholdMs)

    public init() {}

    public func prior(for claim: FCCClaim?) -> (alpha: Double, beta: Double) {
        switch claim {
        case nil: return (1.0, 1.0)
        case .none?: return (0.4, 1.6)
        case .outdoorOnly?: return (1.2, 0.8)
        case .inVehicleLTE?: return (1.8, 0.2)
        case .inVehicle5G?: return (1.9, 0.1)
        }
    }

    public func estimate(claim: FCCClaim?, crowd: CellEvidence?, own: CellEvidence?) -> CoverageEstimate {
        let (alpha, beta) = prior(for: claim)
        var passes = 0.0, ok = 0.0
        var rttNumerator = 0.0, rttWeight = 0.0
        if let crowd {
            passes += crowd.passes
            ok += crowd.ok
            if let r = crowd.rttMs { rttNumerator += r * crowd.passes; rttWeight += crowd.passes }
        }
        if let own {
            passes += ownWeight * own.passes
            ok += ownWeight * own.ok
            if let r = own.rttMs { rttNumerator += r * ownWeight * own.passes; rttWeight += ownWeight * own.passes }
        }
        let p = (alpha + ok) / (alpha + beta + passes)
        let rtt = rttWeight > 0 ? rttNumerator / rttWeight : nil

        let state: CoverageState
        if claim == nil && passes < 0.5 {
            state = .unknown
        } else if p < deadBelow {
            state = .dead
        } else if p < spottyBelow || (rtt ?? 0) > slowRttMs {
            state = .spotty
        } else {
            state = .good
        }
        return CoverageEstimate(probability: p, state: state, passes: passes, claim: claim, rttMs: rtt)
    }
}

/// One downloaded 5-character tile: FCC claims plus crowd evidence per cell.
public struct CoverageTile: Sendable, Equatable {
    public let id: String
    public let carrier: Carrier
    public let fetchedAt: Date
    /// 256-byte, 2-bit-per-cell FCC bitmap, or nil if FCC data isn't imported here.
    public let fcc: [UInt8]?
    /// Crowd evidence by cell index (0..<1024).
    public let crowd: [Int: CellEvidence]

    public init(id: String, carrier: Carrier, fetchedAt: Date, fcc: [UInt8]?, crowd: [Int: CellEvidence]) {
        self.id = id
        self.carrier = carrier
        self.fetchedAt = fetchedAt
        self.fcc = (fcc?.count == 256) ? fcc : nil
        self.crowd = crowd
    }

    public func claim(at index: Int) -> FCCClaim? {
        guard let fcc, (0..<Geohash.cellsPerTile).contains(index) else { return nil }
        return FCCClaim(rawValue: (fcc[index >> 2] >> UInt8((index & 3) * 2)) & 3)
    }
}

// MARK: - Wire format (GET /v1/tiles)

public struct TilesResponse: Decodable, Sendable {
    public let carrier: Carrier
    public let tiles: [TileDTO]

    public struct TileDTO: Codable, Sendable {
        public let tile: String
        public let fcc: String?
        public let cells: [CellDTO]
    }

    /// `[suffix, passes, okWeight, rttMs|null]`
    public struct CellDTO: Codable, Sendable {
        public let suffix: String
        public let passes: Double
        public let ok: Double
        public let rttMs: Double?

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            suffix = try c.decode(String.self)
            passes = try c.decode(Double.self)
            ok = try c.decode(Double.self)
            rttMs = try c.decodeIfPresent(Double.self)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(suffix)
            try c.encode(passes)
            try c.encode(ok)
            if let rttMs { try c.encode(rttMs) } else { try c.encodeNil() }
        }
    }
}

extension TilesResponse.TileDTO {
    public func coverageTile(carrier: Carrier, fetchedAt: Date) -> CoverageTile? {
        guard Geohash.isValid(tile, length: Geohash.tilePrecision) else { return nil }
        var crowd: [Int: CellEvidence] = [:]
        for cell in cells {
            guard let idx = Geohash.index(suffix: cell.suffix), cell.passes > 0 else { continue }
            crowd[idx] = CellEvidence(passes: cell.passes, ok: min(cell.ok, cell.passes), rttMs: cell.rttMs)
        }
        let bytes = fcc.flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) }
        return CoverageTile(id: tile, carrier: carrier, fetchedAt: fetchedAt, fcc: bytes, crowd: crowd)
    }
}
