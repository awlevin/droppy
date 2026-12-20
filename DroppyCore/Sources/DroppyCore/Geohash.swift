import Foundation

/// Geohash encoding. Droppy uses 7-character geohashes as coverage *cells*
/// (~150 m x 120 m in Colorado) and 5-character geohashes as download *tiles*
/// (~4.9 km x 3.9 km, 32 x 32 = 1024 cells). See docs/API.md.
public enum Geohash {
    public static let cellPrecision = 7
    public static let tilePrecision = 5
    public static let cellsPerTile = 1024

    static let alphabet: [Character] = Array("0123456789bcdefghjkmnpqrstuvwxyz")
    static let decodeTable: [Character: Int] = {
        var table: [Character: Int] = [:]
        for (i, c) in alphabet.enumerated() { table[c] = i }
        return table
    }()

    public static func encode(_ c: Coordinate, precision: Int) -> String {
        var latLo = -90.0, latHi = 90.0, lonLo = -180.0, lonHi = 180.0
        var chars: [Character] = []
        chars.reserveCapacity(precision)
        var bits = 0, value = 0, evenBit = true
        while chars.count < precision {
            if evenBit {
                let mid = (lonLo + lonHi) / 2
                if c.longitude >= mid { value = (value << 1) | 1; lonLo = mid } else { value <<= 1; lonHi = mid }
            } else {
                let mid = (latLo + latHi) / 2
                if c.latitude >= mid { value = (value << 1) | 1; latLo = mid } else { value <<= 1; latHi = mid }
            }
            evenBit.toggle()
            bits += 1
            if bits == 5 {
                chars.append(alphabet[value])
                bits = 0
                value = 0
            }
        }
        return String(chars)
    }

    public static func cell(for c: Coordinate) -> String { encode(c, precision: cellPrecision) }
    public static func tile(for c: Coordinate) -> String { encode(c, precision: tilePrecision) }

    public static func isValid(_ hash: String, length: Int? = nil) -> Bool {
        if let length, hash.count != length { return false }
        return !hash.isEmpty && hash.allSatisfy { decodeTable[$0] != nil }
    }

    public static func bounds(_ hash: String) -> GeoBox? {
        var latLo = -90.0, latHi = 90.0, lonLo = -180.0, lonHi = 180.0
        var evenBit = true
        for ch in hash {
            guard let v = decodeTable[ch] else { return nil }
            for shift in stride(from: 4, through: 0, by: -1) {
                let bit = (v >> shift) & 1
                if evenBit {
                    let mid = (lonLo + lonHi) / 2
                    if bit == 1 { lonLo = mid } else { lonHi = mid }
                } else {
                    let mid = (latLo + latHi) / 2
                    if bit == 1 { latLo = mid } else { latHi = mid }
                }
                evenBit.toggle()
            }
        }
        return GeoBox(minLatitude: latLo, maxLatitude: latHi, minLongitude: lonLo, maxLongitude: lonHi)
    }

    public static func center(_ hash: String) -> Coordinate? { bounds(hash)?.center }

    /// Index (0..<1024) of a 7-character cell inside its 5-character tile.
    public static func indexInTile(cell: String) -> Int? {
        guard cell.count == cellPrecision else { return nil }
        let chars = Array(cell)
        guard let hi = decodeTable[chars[5]], let lo = decodeTable[chars[6]] else { return nil }
        return (hi << 5) | lo
    }

    /// Index (0..<1024) of a two-character cell suffix.
    public static func index(suffix: String) -> Int? {
        let chars = Array(suffix)
        guard chars.count == 2, let hi = decodeTable[chars[0]], let lo = decodeTable[chars[1]] else { return nil }
        return (hi << 5) | lo
    }

    public static func cell(tile: String, index: Int) -> String {
        tile + String(alphabet[(index >> 5) & 31]) + String(alphabet[index & 31])
    }

    /// The smallest string greater than every hash starting with `prefix`; handy for
    /// SQL range scans (`cell >= prefix AND cell < upperBound(prefix)`).
    public static func upperBound(prefix: String) -> String { prefix + "{" } // "{" sorts after "z"

    /// Tiles needed to cover a corridor around `points`: every tile containing a
    /// point, or a point `buffer` meters away from it in any of 8 directions.
    public static func tiles(covering points: [Coordinate], buffer: Double) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        func add(_ c: Coordinate) {
            let t = tile(for: c)
            if seen.insert(t).inserted { ordered.append(t) }
        }
        for p in points {
            add(p)
            guard buffer > 0 else { continue }
            for bearing in stride(from: 0.0, to: 360.0, by: 45.0) {
                add(Geo.destination(from: p, bearing: bearing, distance: buffer))
            }
        }
        return ordered
    }
}
