import Foundation
import os.log

private struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        return nil
    }
}

struct ApiResponseModel<T: Decodable>: Decodable {
    let isSucced: Bool
    let result: T?
    let errorMessage: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        let keyMap = Dictionary(
            container.allKeys.map { ($0.stringValue.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        if let succedKey = keyMap["issucced"] {
            self.isSucced = try container.decodeIfPresent(Bool.self, forKey: succedKey) ?? false
        } else {
            self.isSucced = false
        }

        if let resultKey = keyMap["result"] {
            self.result = try container.decodeIfPresent(T.self, forKey: resultKey)
        } else {
            self.result = nil
        }

        if let errorKey = keyMap["errormessage"] {
            self.errorMessage = try container.decodeIfPresent(String.self, forKey: errorKey)
        } else {
            self.errorMessage = nil
        }
    }
}

private struct ApiStatusResponse: Decodable {
    let isSucced: Bool
    let errorMessage: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        let keyMap = Dictionary(
            container.allKeys.map { ($0.stringValue.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        if let succedKey = keyMap["issucced"] {
            self.isSucced = try container.decodeIfPresent(Bool.self, forKey: succedKey) ?? false
        } else {
            self.isSucced = false
        }

        if let errorKey = keyMap["errormessage"] {
            self.errorMessage = try container.decodeIfPresent(String.self, forKey: errorKey)
        } else {
            self.errorMessage = nil
        }
    }
}

struct TabSwitchEvent: Codable, Sendable {
    let id: Int
    let userId: String
    let deviceId: Int
    let startTime: Date
    let endTime: Date?
    let duration: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userId
        case deviceId
        case startTime
        case endTime
        case duration
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(userId, forKey: .userId)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(startTime, forKey: .startTime)
        try container.encode(endTime, forKey: .endTime)
        try container.encode(duration, forKey: .duration)
    }
}

final class TabSwitchService {
    static let shared = TabSwitchService()

    private let masterBaseURL = "https://mdmmaster.safe4sure.ai"

    private init() {}

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let dateString = try container.decode(String.self)

            let fractionalISO = ISO8601DateFormatter()
            fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractionalISO.date(from: dateString) {
                return date
            }

            let basicISO = ISO8601DateFormatter()
            basicISO.formatOptions = [.withInternetDateTime]
            if let date = basicISO.date(from: dateString) {
                return date
            }

            let fallbackFormats = [
                "yyyy-MM-dd'T'HH:mm:ss.SSSSSSS",
                "yyyy-MM-dd'T'HH:mm:ss.SSS",
                "yyyy-MM-dd'T'HH:mm:ss"
            ]
            for format in fallbackFormats {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = TimeZone(secondsFromGMT: 0)
                df.dateFormat = format
                if let date = df.date(from: dateString) {
                    return date
                }
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid date string: \(dateString)"
            )
        }
        return decoder
    }

    func getLatestUnfinishedTabSwitchEvent(userId: String, deviceId: Int? = nil) async -> TabSwitchEvent? {
        let trimmedUserId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserId.isEmpty else { return nil }

        guard var components = URLComponents(string: "\(masterBaseURL)/api/TabSwitchEvent/filter") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "userId", value: trimmedUserId)]

        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                os_log("GetLatestUnfinishedTabSwitchEvent failed with HTTP %d", code)
                return nil
            }

            let decoded = try makeDecoder().decode(ApiResponseModel<[TabSwitchEvent]>.self, from: data)
            guard decoded.isSucced, let events = decoded.result else {
                return nil
            }

            return events
                .filter { event in
                    event.endTime == nil && (deviceId == nil || event.deviceId == deviceId)
                }
                .sorted { $0.startTime > $1.startTime }
                .first
        } catch {
            os_log("GetLatestUnfinishedTabSwitchEvent error: %{public}@", error.localizedDescription)
            return nil
        }
    }

    func postTabSwitchEvent(_ tabEvent: TabSwitchEvent) async -> TabSwitchEvent? {
        guard let url = URL(string: "\(masterBaseURL)/api/TabSwitchEvent") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        do {
            request.httpBody = try makeEncoder().encode(tabEvent)
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let http = response as? HTTPURLResponse else { return nil }
            guard (200...299).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                os_log("PostTabSwitchEvent failed %d: %{public}@", http.statusCode, body)
                return nil
            }

            let decoded = try makeDecoder().decode(ApiResponseModel<TabSwitchEvent>.self, from: data)
            if decoded.isSucced {
                return decoded.result
            }

            os_log("PostTabSwitchEvent failed: %{public}@", decoded.errorMessage ?? "Null or unsuccessful API response")
            return nil
        } catch {
            os_log("PostTabSwitchEvent error: %{public}@", error.localizedDescription)
            return nil
        }
    }

    func updateTabSwitchEvent(eventId: Int, updateData: TabSwitchEvent) async -> Bool {
        guard let url = URL(string: "\(masterBaseURL)/api/TabSwitchEvent/\(eventId)") else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        do {
            request.httpBody = try makeEncoder().encode(updateData)
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let http = response as? HTTPURLResponse else { return false }
            guard (200...299).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                os_log("UpdateTabSwitchEvent failed for event %d (%d): %{public}@", eventId, http.statusCode, body)
                return false
            }

            let responseString = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if responseString.isEmpty {
                return true
            }

            let decoded = try makeDecoder().decode(ApiStatusResponse.self, from: data)
            if !decoded.isSucced {
                os_log("UpdateTabSwitchEvent failed for event %d: %{public}@", eventId, decoded.errorMessage ?? "Unknown error")
                return false
            }

            return true
        } catch {
            os_log("UpdateTabSwitchEvent error for event %d: %{public}@", eventId, error.localizedDescription)
            return false
        }
    }
}
