import Foundation

/// Body of `POST /v1/samples` (docs/API.md).
public struct SampleUpload: Encodable, Sendable {
    public var deviceId: UUID
    public var app: String
    public var samples: [ProbeSample]

    public init(deviceId: UUID, app: String, samples: [ProbeSample]) {
        self.deviceId = deviceId
        self.app = app
        self.samples = samples
    }

    enum CodingKeys: String, CodingKey { case deviceId, app, samples }
    enum SampleKeys: String, CodingKey {
        case id, tripId, carrier, t, lat, lon, acc, speed, course, outcome, rttMs, radio, trigger
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deviceId.uuidString.lowercased(), forKey: .deviceId)
        try c.encode(app, forKey: .app)
        var list = c.nestedUnkeyedContainer(forKey: .samples)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for s in samples {
            var o = list.nestedContainer(keyedBy: SampleKeys.self)
            try o.encode(s.id.uuidString.lowercased(), forKey: .id)
            try o.encode(s.tripId.uuidString.lowercased(), forKey: .tripId)
            try o.encode(s.carrier.rawValue, forKey: .carrier)
            try o.encode(iso.string(from: s.timestamp), forKey: .t)
            try o.encode(s.coordinate.latitude, forKey: .lat)
            try o.encode(s.coordinate.longitude, forKey: .lon)
            try o.encode(s.horizontalAccuracy, forKey: .acc)
            // Explicit nulls rather than missing keys, as the contract says.
            if let v = s.speed, v >= 0 { try o.encode(v, forKey: .speed) } else { try o.encodeNil(forKey: .speed) }
            if let v = s.course, v >= 0 { try o.encode(v, forKey: .course) } else { try o.encodeNil(forKey: .course) }
            try o.encode(s.outcome.rawValue, forKey: .outcome)
            if let v = s.rttMs, s.outcome.isConnected { try o.encode(v, forKey: .rttMs) } else { try o.encodeNil(forKey: .rttMs) }
            if let v = s.radio { try o.encode(v, forKey: .radio) } else { try o.encodeNil(forKey: .radio) }
            try o.encode(s.trigger.rawValue, forKey: .trigger)
        }
    }
}

public struct SampleUploadResult: Decodable, Sendable, Equatable {
    public var accepted: Int
    public var duplicates: Int
    public var rejected: Int
}
