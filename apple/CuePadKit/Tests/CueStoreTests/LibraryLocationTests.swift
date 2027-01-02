import CueStore
import Foundation
import Testing

@Suite struct LibraryLocationTests {

  static let cases: [([String: String], URL, Bool, String, Bool)] = {
    var cases: [([String: String], URL, Bool, String, Bool)] = [
      (["CUEPAD_LIBRARY_DIR": "/tmp/cuepad-isolated"], URL(filePath: "/x"), true, "/tmp/cuepad-isolated", true),
      (["CUEPAD_LIBRARY_DIR": ""], URL(filePath: "/support"), true, "/support/CuePad/Library", false),
      ([:], URL(filePath: "/support"), true, "/support/CuePad/Library", false),
    ]
    #if os(macOS)
    cases.append(([:], URL(filePath: "/support"), false, "/support/CuePad Dev/Library", true))
    #endif
    return cases
  }()

  @Test(arguments: cases)
  func locationFollowsPlatformAndOverride(environment: [String: String], support: URL, release: Bool, directory: String, isolated: Bool) throws {
    let location = try LibraryLocation.resolve(environment: environment, support: support, isRelease: release)
    #expect(location.directory.path == directory && location.isIsolated == isolated)
    #expect(location.databaseURL.path == directory + "/cuepad.db")
  }

  #if os(macOS)
  @Test func buildsFromSourceRefuseTheReleasedLibrary() throws {
    let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let released = support.appending(path: "CuePad/Library", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: released, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: support) }
    let alias = support.appending(path: "alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: released)
    for path in [released.path, released.path + "/", alias.path] {
      #expect(throws: LibraryLocationError.releasedLibrary(key: "CUEPAD_LIBRARY_DIR")) {
        try LibraryLocation.resolve(environment: ["CUEPAD_LIBRARY_DIR": path], support: support, isRelease: false)
      }
    }
    #expect(try LibraryLocation.resolve(environment: ["CUEPAD_LIBRARY_DIR": released.path], support: support, isRelease: true).directory.path == released.path)
  }
  #endif
}
