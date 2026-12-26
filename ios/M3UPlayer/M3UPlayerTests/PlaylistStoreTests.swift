import XCTest
@testable import M3UPlayer

@MainActor
final class PlaylistStoreTests: XCTestCase {
    private func makeFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testPlaylistAndFavoritesSurviveRestart() async throws {
        let folder = makeFolder()
        let store = PlaylistStore(folder: folder)
        store.addDemo()
        let id = try XCTUnwrap(store.playlists.first?.id)
        let first = try await store.channels(of: id)[0]
        store.toggleFavorite(first, in: id)

        let restarted = PlaylistStore(folder: folder)
        XCTAssertEqual(restarted.playlists.map(\.channelCount), [3])
        XCTAssertTrue(restarted.isFavorite(first, in: id))
        let reloaded = try await restarted.channels(of: id)
        XCTAssertEqual(reloaded.count, 3)

        restarted.delete(id)
        XCTAssertTrue(PlaylistStore(folder: folder).playlists.isEmpty)
    }

    func testImportRejectsFileWithoutChannels() async throws {
        let folder = makeFolder()
        let store = PlaylistStore(folder: folder)
        let file = folder.appending(path: "bad.m3u")
        try Data("<html></html>".utf8).write(to: file)
        do {
            try await store.add(file: file)
            XCTFail("Ожидалась ошибка")
        } catch PlaylistError.empty {}
        XCTAssertTrue(store.playlists.isEmpty)
    }

    func testDamagedIndexIsKeptAndReported() throws {
        let folder = makeFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("oops".utf8).write(to: folder.appending(path: "index.json"))
        XCTAssertNotNil(PlaylistStore(folder: folder).errorMessage)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(files.contains { $0.hasSuffix(".broken") })
    }

    func testAddressNormalization() throws {
        XCTAssertEqual(try PlaylistStore.normalize(" example.com/a.m3u\n").absoluteString, "http://example.com/a.m3u")
        XCTAssertThrowsError(try PlaylistStore.normalize("ftp://example.com/a"))
        XCTAssertThrowsError(try PlaylistStore.normalize(""))
    }
}
