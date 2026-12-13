import Foundation
import XCTest
@testable import ContractKit

enum Fixtures {
    static func url(_ name: String, ext: String) -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures") else {
            fatalError("Missing fixture \(name).\(ext)")
        }
        return url
    }

    static func data(_ name: String, ext: String) -> Data {
        try! Data(contentsOf: url(name, ext: ext))
    }

    static func text(_ name: String, ext: String) -> String {
        String(decoding: data(name, ext: ext), as: UTF8.self)
    }

    static var complexYAML: String { text("complex-api", ext: "yaml") }
}

extension XCTestCase {
    func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContractKitTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}