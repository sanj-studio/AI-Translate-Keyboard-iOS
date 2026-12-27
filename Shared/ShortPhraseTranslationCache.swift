import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct ShortPhraseCacheKey: Codable, Hashable, Sendable {
    public let provider: String
    public let modelID: String
    public let sourceCode: String
    public let targetCode: String
    public let tone: String
    public let sourceText: String

    public init(provider: String, modelID: String, sourceCode: String, targetCode: String, tone: String, sourceText: String) {
        self.provider = provider
        self.modelID = modelID
        self.sourceCode = sourceCode
        self.targetCode = targetCode
        self.tone = tone
        self.sourceText = sourceText
    }
}

/// Process-safe JSON LRU cache in the App Group container for short phrases (<= 50 chars).
public struct ShortPhraseTranslationCache: Sendable {
    public static let maxEntries = 300
    public static let maxSourceCharacters = 50

    public struct Entry: Codable, Equatable, Sendable {
        public let key: ShortPhraseCacheKey
        public let translatedText: String
        public let updatedAt: Date
    }

    private struct Document: Codable {
        var entries: [Entry]
    }

    public let fileURL: URL
    public let maxEntries: Int
    private let lockURL: URL

    public init(fileURL: URL, maxEntries: Int = ShortPhraseTranslationCache.maxEntries) throws {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.lockURL = directory.appendingPathComponent("short-phrase-cache.lock", isDirectory: false)
    }

    public static var live: Self? {
        #if os(iOS)
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.groupID) else {
            return nil
        }
        return try? Self(fileURL: url.appendingPathComponent("TransientTranslations/short-phrase-cache.json", isDirectory: false))
        #else
        return nil
        #endif
    }

    public static func cacheKey(for request: TranslationRequest, actualModel: String) -> ShortPhraseCacheKey? {
        guard request.sourceIsOCR != true, request.source.count <= maxSourceCharacters else { return nil }
        return ShortPhraseCacheKey(
            provider: request.settings.selectedProvider.rawValue,
            modelID: actualModel,
            sourceCode: request.settings.source.code,
            targetCode: request.settings.target.code,
            tone: request.settings.tone.rawValue,
            sourceText: request.source
        )
    }

    public func lookup(key: ShortPhraseCacheKey, now: Date = Date()) -> String? {
        (try? locked {
            var doc = readDocument()
            guard let index = doc.entries.firstIndex(where: { $0.key == key }) else { return nil }
            let hit = Entry(key: key, translatedText: doc.entries[index].translatedText, updatedAt: now)
            if index != 0 {
                doc.entries.remove(at: index)
                doc.entries.insert(hit, at: 0)
            } else {
                doc.entries[0] = hit
            }
            try writeDocument(doc)
            return hit.translatedText
        }) ?? nil
    }

    public func insert(key: ShortPhraseCacheKey, translatedText: String, now: Date = Date()) {
        try? locked {
            var doc = readDocument()
            doc.entries.removeAll(where: { $0.key == key })
            doc.entries.insert(Entry(key: key, translatedText: translatedText, updatedAt: now), at: 0)
            if doc.entries.count > maxEntries {
                doc.entries.removeLast(doc.entries.count - maxEntries)
            }
            try writeDocument(doc)
        }
    }

    public func entryCount() -> Int {
        (try? locked { readDocument().entries.count }) ?? 0
    }

    public func clear() throws {
        try locked {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw TranslationFailure.noSharedContainer }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw TranslationFailure.noSharedContainer }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }

    private func readDocument() -> Document {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let doc = try? JSONDecoder().decode(Document.self, from: data) else {
            return Document(entries: [])
        }
        return doc
    }

    private func writeDocument(_ doc: Document) throws {
        let data = try JSONEncoder().encode(doc)
        try data.write(to: fileURL, options: .atomic)
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: fileURL.path
        )
        #endif
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        var excluded = fileURL
        try? excluded.setResourceValues(resource)
    }
}
