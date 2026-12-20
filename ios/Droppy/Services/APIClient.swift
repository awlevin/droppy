import DroppyCore
import Foundation

enum APIError: Error, LocalizedError {
    case notConfigured
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "No Droppy server is configured."
        case .http(let code): return "Server returned HTTP \(code)."
        }
    }
}

/// Talks to the Droppy server (docs/API.md).
struct APIClient {
    var baseURL: URL?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// "0.1.0 (12)"
    static let versionLabel: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }()

    static let appIdentifier = "droppy-ios/\(versionLabel)"

    private func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard let baseURL else { throw APIError.notConfigured }
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { comps?.queryItems = query }
        guard let url = comps?.url else { throw APIError.notConfigured }
        return url
    }

    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else { throw APIError.http(http.statusCode) }
    }

    func health() async throws -> Bool {
        let (data, response) = try await Self.session.data(from: try url("v1/health"))
        try check(response)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["ok"] as? Bool ?? false
    }

    /// Up to 64 tiles per call.
    func tiles(_ ids: [String], carrier: Carrier) async throws -> [TilesResponse.TileDTO] {
        let u = try url("v1/tiles", query: [
            URLQueryItem(name: "carrier", value: carrier.rawValue),
            URLQueryItem(name: "ids", value: ids.joined(separator: ",")),
        ])
        var request = URLRequest(url: u)
        request.setValue(Self.appIdentifier, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await Self.session.data(for: request)
        try check(response)
        return try JSONDecoder().decode(TilesResponse.self, from: data).tiles
    }

    func upload(_ body: SampleUpload) async throws -> SampleUploadResult {
        var request = URLRequest(url: try url("v1/samples"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.appIdentifier, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await Self.session.data(for: request)
        try check(response)
        return try JSONDecoder().decode(SampleUploadResult.self, from: data)
    }
}
