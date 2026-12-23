import Foundation

struct DriveFile: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    var modifiedTime: Date?
    var size: Int?
    var appProperties: [String: String]?
}

/// Narrow storage protocol enabling deterministic mocked Drive tests with zero network or credentials.
protocol CloudDriveClient: Sendable {
    func listFiles(name: String?, token: String) async throws -> [DriveFile]
    func downloadFile(fileID: String, token: String) async throws -> Data
    func createFile(
        name: String,
        content: Data,
        mimeType: String,
        appProperties: [String: String],
        token: String
    ) async throws -> DriveFile
    func updateFile(
        fileID: String,
        content: Data,
        mimeType: String,
        appProperties: [String: String],
        token: String
    ) async throws -> DriveFile
    func deleteFile(fileID: String, token: String) async throws
}

/// Google Drive API v3 client strictly scoped to `appDataFolder`.
final class GoogleDriveAPI: CloudDriveClient, Sendable {
    static let baseAPI = "https://www.googleapis.com/drive/v3/files"
    static let uploadAPI = "https://www.googleapis.com/upload/drive/v3/files"
    static let appDataSpace = "appDataFolder"

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.urlCache = nil
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 45
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Request Builders (also exercised directly by unit tests)

    static func listRequest(name: String?, token: String) throws -> URLRequest {
        var components = URLComponents(string: baseAPI)!
        var items: [URLQueryItem] = [
            .init(name: "spaces", value: appDataSpace),
            .init(name: "fields", value: "files(id,name,modifiedTime,size,appProperties)"),
            .init(name: "pageSize", value: "100"),
        ]
        if let name, !name.isEmpty {
            let escaped = name
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            items.append(.init(name: "q", value: "name = '\(escaped)' and trashed = false"))
        } else {
            items.append(.init(name: "q", value: "trashed = false"))
        }
        components.queryItems = items
        guard let url = components.url else { throw CloudError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func downloadRequest(fileID: String, token: String) throws -> URLRequest {
        guard isValidFileID(fileID) else { throw CloudError.invalidResponse }
        var components = URLComponents(string: "\(baseAPI)/\(fileID)")!
        components.queryItems = [.init(name: "alt", value: "media")]
        guard let url = components.url else { throw CloudError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func createRequest(
        name: String,
        content: Data,
        mimeType: String,
        appProperties: [String: String],
        token: String
    ) throws -> URLRequest {
        guard content.count <= CloudSchema.maxPayloadBytes else { throw CloudError.payloadTooLarge }
        var components = URLComponents(string: uploadAPI)!
        components.queryItems = [
            .init(name: "uploadType", value: "multipart"),
            .init(name: "fields", value: "id,name,modifiedTime,size,appProperties"),
        ]
        guard let url = components.url else { throw CloudError.invalidResponse }
        let boundary = "tuba-boundary-\(UUID().uuidString)"
        let metadata: [String: Any] = [
            "name": name,
            "parents": [appDataSpace],
            "appProperties": appProperties,
        ]
        let metaData = try JSONSerialization.data(withJSONObject: metadata)
        let body = multipartBody(boundary: boundary, metadata: metaData, content: content, mimeType: mimeType)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func updateRequest(
        fileID: String,
        content: Data,
        mimeType: String,
        appProperties: [String: String],
        token: String
    ) throws -> URLRequest {
        guard isValidFileID(fileID) else { throw CloudError.invalidResponse }
        guard content.count <= CloudSchema.maxPayloadBytes else { throw CloudError.payloadTooLarge }
        var components = URLComponents(string: "\(uploadAPI)/\(fileID)")!
        components.queryItems = [
            .init(name: "uploadType", value: "multipart"),
            .init(name: "fields", value: "id,name,modifiedTime,size,appProperties"),
        ]
        guard let url = components.url else { throw CloudError.invalidResponse }
        let boundary = "tuba-boundary-\(UUID().uuidString)"
        let metadata: [String: Any] = [
            "appProperties": appProperties,
        ]
        let metaData = try JSONSerialization.data(withJSONObject: metadata)
        let body = multipartBody(boundary: boundary, metadata: metaData, content: content, mimeType: mimeType)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func deleteRequest(fileID: String, token: String) throws -> URLRequest {
        guard isValidFileID(fileID) else { throw CloudError.invalidResponse }
        guard let url = URL(string: "\(baseAPI)/\(fileID)") else { throw CloudError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func multipartBody(boundary: String, metadata: Data, content: Data, mimeType: String) -> Data {
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metadata)
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(content)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    private static func isValidFileID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 256 && id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    // MARK: - CloudDriveClient

    func listFiles(name: String?, token: String) async throws -> [DriveFile] {
        let request = try Self.listRequest(name: name, token: token)
        let data = try await send(request)
        struct ListResponse: Decodable {
            struct RawFile: Decodable {
                let id: String
                let name: String
                let modifiedTime: String?
                let size: String?
                let appProperties: [String: String]?
            }
            let files: [RawFile]
        }
        let decoded: ListResponse
        do {
            decoded = try JSONDecoder().decode(ListResponse.self, from: data)
        } catch {
            throw CloudError.invalidResponse
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallback = ISO8601DateFormatter()
        return decoded.files.map { raw in
            let date = raw.modifiedTime.flatMap { precise.date(from: $0) ?? fallback.date(from: $0) }
            return DriveFile(
                id: raw.id,
                name: raw.name,
                modifiedTime: date,
                size: raw.size.flatMap(Int.init),
                appProperties: raw.appProperties
            )
        }
    }

    func downloadFile(fileID: String, token: String) async throws -> Data {
        let request = try Self.downloadRequest(fileID: fileID, token: token)
        let data = try await send(request)
        guard data.count <= CloudSchema.maxPayloadBytes else { throw CloudError.payloadTooLarge }
        return data
    }

    func createFile(
        name: String,
        content: Data,
        mimeType: String,
        appProperties: [String: String],
        token: String
    ) async throws -> DriveFile {
        let request = try Self.createRequest(
            name: name,
            content: content,
            mimeType: mimeType,
            appProperties: appProperties,
            token: token
        )
        let data = try await send(request)
        return try decodeDriveFile(from: data)
    }

    func updateFile(
        fileID: String,
        content: Data,
        mimeType: String,
        appProperties: [String: String],
        token: String
    ) async throws -> DriveFile {
        let request = try Self.updateRequest(
            fileID: fileID,
            content: content,
            mimeType: mimeType,
            appProperties: appProperties,
            token: token
        )
        let data = try await send(request)
        return try decodeDriveFile(from: data)
    }

    func deleteFile(fileID: String, token: String) async throws {
        let request = try Self.deleteRequest(fileID: fileID, token: token)
        _ = try await send(request, acceptEmpty: true)
    }

    private func decodeDriveFile(from data: Data) throws -> DriveFile {
        struct RawFile: Decodable {
            let id: String
            let name: String
            let modifiedTime: String?
            let size: String?
            let appProperties: [String: String]?
        }
        guard let raw = try? JSONDecoder().decode(RawFile.self, from: data) else {
            throw CloudError.invalidResponse
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallback = ISO8601DateFormatter()
        return DriveFile(
            id: raw.id,
            name: raw.name,
            modifiedTime: raw.modifiedTime.flatMap { precise.date(from: $0) ?? fallback.date(from: $0) },
            size: raw.size.flatMap(Int.init),
            appProperties: raw.appProperties
        )
    }

    private func send(_ request: URLRequest, acceptEmpty: Bool = false) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CloudError.cancelled
        } catch let urlError as URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                throw CloudError.offline
            case .timedOut:
                throw CloudError.timeout
            case .cancelled:
                throw CloudError.cancelled
            default:
                throw CloudError.offline
            }
        } catch {
            throw CloudError.offline
        }

        guard let http = response as? HTTPURLResponse else {
            throw CloudError.invalidResponse
        }
        if (200...299).contains(http.statusCode) {
            if acceptEmpty && data.isEmpty { return Data() }
            return data
        }
        throw Self.classifyError(statusCode: http.statusCode, body: data, headers: http.allHeaderFields)
    }

    static func classifyError(statusCode: Int, body: Data, headers: [AnyHashable: Any]) -> CloudError {
        let text = String(decoding: body, as: UTF8.self)
        switch statusCode {
        case 401:
            return .authExpired
        case 403:
            if text.contains("ACCESS_TOKEN_SCOPE_INSUFFICIENT") || text.contains("insufficientPermissions") {
                return .driveScopeRevoked
            }
            if text.contains("rateLimitExceeded") || text.contains("userRateLimitExceeded") {
                return .rateLimited(retryAfter: parseRetryAfter(headers))
            }
            return .api(403)
        case 404:
            return .missingFile
        case 429:
            return .rateLimited(retryAfter: parseRetryAfter(headers))
        case 500...599:
            return .serverError(statusCode)
        default:
            return .api(statusCode)
        }
    }

    private static func parseRetryAfter(_ headers: [AnyHashable: Any]) -> TimeInterval? {
        for (k, v) in headers {
            if String(describing: k).lowercased() == "retry-after",
               let seconds = TimeInterval(String(describing: v).trimmingCharacters(in: .whitespaces)) {
                return min(300, max(1, seconds))
            }
        }
        return nil
    }
}
