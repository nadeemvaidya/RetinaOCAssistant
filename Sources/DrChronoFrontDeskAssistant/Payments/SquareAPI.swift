import CopayCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads from Square: payments taken, and the customer profile attached to one. It never writes to Square.
struct SquareAPI {
    static let base = "https://connect.squareup.com"
    let token: String
    private let session = URLSession(configuration: .ephemeral)

    private func get(_ path: String, query: [String: String] = [:]) async throws -> [String: Any] {
        // The token goes to Square and nowhere else.
        guard path.hasPrefix("/v2/"), var components = URLComponents(string: Self.base + path) else {
            throw AppError("Refusing to call \(path)")
        }
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else { throw AppError("Refusing to call \(path)") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            throw AppError("Square could not be reached. \(error.localizedDescription)")
        }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw AppError("Square rejected the access token. Enter a new one in Settings > Payments.") }
        if status == 403 { throw AppError("The Square access token is not allowed to read this. It needs PAYMENTS_READ and CUSTOMERS_READ.") }
        if status == 429 { throw AppError("Square asked the app to slow down. It will try again at the next check.") }
        guard (200..<300).contains(status) else { throw AppError("Square answered with an error (\(status)).") }
        return ((try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]) ?? [:]
    }

    private static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /// Every payment taken between two moments, oldest first.
    func payments(from: Date, to: Date) async throws -> [SquarePayment] {
        var out: [SquarePayment] = []
        var cursor: String?
        var pages = 0
        repeat {
            var query = ["begin_time": Self.stamp(from), "end_time": Self.stamp(to), "sort_order": "ASC", "limit": "100"]
            if let c = cursor { query["cursor"] = c }
            let answer = try await get("/v2/payments", query: query)
            out += ((answer["payments"] as? [[String: Any]]) ?? []).compactMap { SquarePayment($0) }
            cursor = (answer["cursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            pages += 1
        } while cursor != nil && pages < 50
        return out
    }

    func customer(_ id: String) async throws -> SquareCustomer? {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safe.isEmpty, safe == id else { return nil }
        return ((try await get("/v2/customers/\(safe)"))["customer"] as? [String: Any]).flatMap { SquareCustomer($0) }
    }

    /// The names of the account's locations: a way to check that the token works.
    func locations() async throws -> [String] {
        (((try await get("/v2/locations"))["locations"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    }
}
