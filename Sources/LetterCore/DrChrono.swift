import Foundation
@_exported import DrChronoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The sign-in, the token manager and the error type are shared with the rest of the app (DrChronoKit).
// This client READS from DrChrono. Its single write is filling in an EMPTY Referring Doctor section of a
// patient's chart, and only when that is switched on in Settings (see Recipients.swift).

/// Reads only, except `patchPatient`.
public final class DrChrono: @unchecked Sendable {
    public let tokens: TokenManager
    private let session: URLSession
    private let base = "https://app.drchrono.com"

    public init(tokens: TokenManager) {
        self.tokens = tokens
        self.session = URLSession(configuration: .ephemeral)
    }

    private func makeURL(_ pathOrURL: String, _ query: [(String, String)]) throws -> URL {
        let raw = pathOrURL.hasPrefix("http") ? pathOrURL : base + pathOrURL
        guard var comps = URLComponents(string: raw) else { throw DCError.unexpected("bad address") }
        // A "next page" address on the bare domain would be redirected to app.drchrono.com, and a redirect
        // drops the sign-in from the request, which DrChrono then answers with 401.
        if comps.host == "drchrono.com" || comps.host == "www.drchrono.com" { comps.host = "app.drchrono.com" }
        if !query.isEmpty {
            comps.queryItems = (comps.queryItems ?? []) + query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let u = comps.url, let host = u.host, u.scheme == "https",
              host == "drchrono.com" || host.hasSuffix(".drchrono.com") else {
            throw DCError.unexpected("refusing to send the DrChrono sign-in to another address")
        }
        return u
    }

    /// One GET. A 401 is answered by one token refresh and one more try.
    private func get(_ path: String, query: [(String, String)]) async throws -> Data {
        let u = try makeURL(path, query)
        let label = "GET \(u.path)"
        var access = try await tokens.access()
        for attempt in 0..<2 {
            var req = URLRequest(url: u)
            req.httpMethod = "GET"
            req.timeoutInterval = 60
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: req)
            } catch {
                throw DCError.network(error.localizedDescription)
            }
            let http = result.1 as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401 {
                if attempt == 0 {
                    access = try await tokens.refresh(ifStillUsing: access)
                    continue
                }
                throw DCError.http(401, label, "refused with a freshly renewed sign-in")
            }
            if status == 429 {
                throw DCError.rateLimited(await tokens.limited(retryAfter: Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
            }
            if (200..<300).contains(status) { return result.0 }
            throw DCError.http(status, label, String(String(data: result.0, encoding: .utf8)?.prefix(300) ?? ""))
        }
        throw DCError.unexpected("request failed")
    }

    /// The one write. Sent once: when no answer comes back it is reported, never repeated.
    func patchPatient(_ id: Int, json: [String: Any]) async throws {
        let u = try makeURL("/api/patients/\(id)", [])
        let label = "PATCH \(u.path)"
        var access = try await tokens.access()
        for attempt in 0..<2 {
            var req = URLRequest(url: u)
            req.httpMethod = "PATCH"
            req.timeoutInterval = 60
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: req)
            } catch {
                throw DCError.unexpected("DrChrono did not answer \(label); it may or may not have gone through - check the chart")
            }
            let http = result.1 as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401 && attempt == 0 {
                access = try await tokens.refresh(ifStillUsing: access)     // a 401 means nothing was written
                continue
            }
            if status == 429 {
                throw DCError.rateLimited(await tokens.limited(retryAfter: Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
            }
            if (200..<300).contains(status) { return }
            throw DCError.http(status, label, String(String(data: result.0, encoding: .utf8)?.prefix(300) ?? ""))
        }
        throw DCError.http(401, label, "refused with a freshly renewed sign-in")
    }

    /// Uploads a PDF to a patient's chart (Documents) and returns its ID. Sent once: when no answer comes
    /// back it is reported, never repeated, so a document is not filed twice.
    public func uploadDocument(patient: Int, doctor: Int?, date: String, description: String,
                               filename: String, pdf: Data) async throws -> Int {
        guard !pdf.isEmpty else { throw DCError.unexpected("the document is empty - nothing was uploaded") }
        let u = try makeURL("/api/documents", [])
        let label = "POST \(u.path)"
        let boundary = "FDA-\(UUID().uuidString)"
        // DrChrono refuses a document with no doctor. It is filed under the patient's own doctor, as the
        // chart filing part does; the doctor passed in is used only when the patient has none on record.
        let owner = J.int((try? await object("/api/patients/\(patient)", query: []))?["doctor"]) ?? doctor
        guard let doctorID = owner else {
            throw DCError.unexpected("the patient has no doctor on record and none is set in Settings > Sign-In, so DrChrono would refuse the document")
        }
        let fields = [("patient", String(patient)), ("date", date), ("description", description), ("doctor", String(doctorID))]
        var body = Data()
        for (k, v) in fields {
            let plain = v.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(plain)\r\n".utf8))
        }
        let name = filename.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"document\"; filename=\"\(name.isEmpty ? "Document.pdf" : name)\"\r\nContent-Type: application/pdf\r\n\r\n".utf8))
        body.append(pdf)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var access = try await tokens.access()
        for attempt in 0..<2 {
            var req = URLRequest(url: u)
            req.httpMethod = "POST"
            req.timeoutInterval = 180
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: req)
            } catch {
                throw DCError.unexpected("DrChrono did not answer \(label); it may or may not have gone through - check the chart's Documents before saving again")
            }
            let http = result.1 as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401 && attempt == 0 {
                access = try await tokens.refresh(ifStillUsing: access)     // a 401 means nothing was written
                continue
            }
            if status == 429 {
                throw DCError.rateLimited(await tokens.limited(retryAfter: Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
            }
            guard (200..<300).contains(status) else {
                throw DCError.http(status, label, String(String(data: result.0, encoding: .utf8)?.prefix(300) ?? ""))
            }
            let answer = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any] ?? [:]
            guard let id = J.int(answer["id"]) else {
                throw DCError.unexpected("DrChrono accepted the upload but returned no document ID - check the chart's Documents")
            }
            return id
        }
        throw DCError.http(401, label, "refused with a freshly renewed sign-in")
    }

    /// A read. Reads are safe to repeat, so a 5xx or a dropped connection gets three tries.
    public func getJSON(_ path: String, query: [(String, String)] = []) async throws -> Any {
        var lastError: Error = DCError.unexpected("no attempt made")
        for attempt in 0..<3 {
            do {
                let data = try await get(path, query: query)
                return try JSONSerialization.jsonObject(with: data)
            } catch let e as DCError {
                switch e {
                case .http(let s, _, _) where s >= 500: lastError = e
                case .network: lastError = e
                default: throw e
                }
            }
            try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
        }
        throw lastError
    }

    public func object(_ path: String, query: [(String, String)] = []) async throws -> [String: Any] {
        (try await getJSON(path, query: query) as? [String: Any]) ?? [:]
    }

    /// Every page of a list ("results" on most endpoints, "data" on a few newer ones).
    public func getAll(_ path: String, query: [(String, String)] = [], maxPages: Int = 40) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        var q = query
        var next: String? = path
        var pages = 0
        while let n = next, !n.isEmpty, pages < maxPages {
            guard let d = try await getJSON(n, query: q) as? [String: Any] else { break }
            if let r = d["results"] as? [[String: Any]] {
                out += r
            } else if let r = d["data"] as? [[String: Any]] {
                out += r
            }
            next = d["next"] as? String      // `next` already carries the parameters
            q = []
            pages += 1
        }
        return out
    }

    /// For the check in Settings: the answer to a read, as a status only.
    public func probe(_ path: String, query: [(String, String)] = []) async -> String {
        do {
            _ = try await get(path, query: query)
            return "OK"
        } catch let e as DCError {
            return e.description
        } catch {
            return "failed"
        }
    }
}
