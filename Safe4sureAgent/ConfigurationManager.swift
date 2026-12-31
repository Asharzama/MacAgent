import Foundation

enum ConfigurationError: LocalizedError {
    case fileNotFound(String)
    case invalidAPIBaseURL

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let fileName):
            return "Configuration file not found: \(fileName)"
        case .invalidAPIBaseURL:
            return "The apiBaseUrl setting is missing or invalid"
        }
    }
}

enum ConfigurationManager {
    private static var settings: [String: String]?

    static func loadConfiguration(fileName: String = "appsettings.json") throws {
        guard let fileURL = configurationFileURL(fileName: fileName) else {
            throw ConfigurationError.fileNotFound(fileName)
        }

        let data = try Data(contentsOf: fileURL)
        let loadedSettings = try JSONDecoder().decode([String: String].self, from: data)
        guard let baseURLString = loadedSettings["apiBaseUrl"],
              let baseURL = URL(string: baseURLString),
              baseURL.scheme == "https",
              baseURL.host != nil else {
            throw ConfigurationError.invalidAPIBaseURL
        }

        settings = loadedSettings
    }

    static func get(_ key: String) -> String? {
        settings?[key]
    }

    static func apiURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        guard let baseURLString = get("apiBaseUrl"),
              var url = URL(string: baseURLString) else {
            return nil
        }

        for component in path.split(separator: "/") {
            url.appendPathComponent(String(component))
        }

        if !queryItems.isEmpty {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return nil
            }
            components.queryItems = queryItems
            return components.url
        }
        return url
    }

    private static func configurationFileURL(fileName: String) -> URL? {
        let fileURL = URL(fileURLWithPath: fileName)
        if let resourceURL = Bundle.main.url(
            forResource: fileURL.deletingPathExtension().lastPathComponent,
            withExtension: fileURL.pathExtension
        ) {
            return resourceURL
        }

        var directory = URL(fileURLWithPath: CommandLine.arguments[0])
            .standardizedFileURL
            .deletingLastPathComponent()
        while directory.path != "/" {
            if directory.pathExtension == "app" {
                let resourceURL = directory
                    .appendingPathComponent("Contents/Resources", isDirectory: true)
                    .appendingPathComponent(fileName)
                if FileManager.default.fileExists(atPath: resourceURL.path) {
                    return resourceURL
                }
            }
            directory.deleteLastPathComponent()
        }

        let installedURL = URL(fileURLWithPath: "/Applications/Safe4sureAgent.app/Contents/Resources")
            .appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: installedURL.path) ? installedURL : nil
    }
}
