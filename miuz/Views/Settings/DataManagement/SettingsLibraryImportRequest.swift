import Foundation

struct SettingsLibraryImportRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
    private let sessionID: ObjectIdentifier
    private let generation: UInt64

    init(urls: [URL], session: AnyObject, generation: UInt64) {
        self.urls = urls
        self.sessionID = ObjectIdentifier(session)
        self.generation = generation
    }

    func matches(session: AnyObject?, generation: UInt64) -> Bool {
        guard let session else { return false }
        return self.generation == generation && sessionID == ObjectIdentifier(session)
    }
}
