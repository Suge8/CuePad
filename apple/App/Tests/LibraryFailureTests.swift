import CueStore
import Foundation
import SQLite3
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct LibraryFailureTests {
    private func library(version: Int, setup: String) throws -> LibraryLocation {
        let directory = TestLibraries.makeDirectory()
        var db: OpaquePointer?
        try #require(sqlite3_open(directory.appending(path: "cuepad.db").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, "\(setup); PRAGMA user_version = \(version);", nil, nil, nil) == SQLITE_OK)
        return try LibraryLocation.resolve(environment: [LibraryLocation.environmentKey: directory.path])
    }

    private func failure(of location: LibraryLocation) throws -> LibraryFailure {
        do {
            _ = try CueStore(location: location)
        } catch {
            return LibraryFailure(error, location: location)
        }
        throw Unexpected.opened
    }

    private enum Unexpected: Error { case opened }

    @Test func 更早或更新版本建的库_打不开但不终止_失败带原文与库版本_说明各自怎么办() throws {
        let older = try failure(of: library(version: 13, setup: "CREATE TABLE cards (id TEXT)"))
        let newer = try failure(of: library(version: 999, setup: "CREATE TABLE cards (id TEXT)"))

        #expect(older.version == 13 && older.olderLibrary && !older.newerLibrary)
        #expect(newer.version == 999 && newer.newerLibrary && !newer.olderLibrary)
        #expect(newer.summary(redownload: false) != older.summary(redownload: false))
        #expect(older.diagnostics.contains(older.reason) && older.diagnostics.contains("13"))
        #expect(!older.summary(redownload: false).contains(older.reason))
    }
}
