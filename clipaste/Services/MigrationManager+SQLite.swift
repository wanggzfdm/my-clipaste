import Foundation
import SQLite3
import SwiftData
import UniformTypeIdentifiers

// MARK: - WAL-Safe Temporary Copy

extension MigrationManager {
    /// Copies a SQLite database file (plus any sibling `-wal` / `-shm` files) to `NSTemporaryDirectory()`
    /// to avoid locking the original location while preserving uncheckpointed WAL writes.
    /// Call `removeTemporaryDatabase(at:)` when finished.
    nonisolated static func copyToTemporaryLocation(from fileURL: URL) throws -> URL {
        let temporaryDirectory = URL(
            fileURLWithPath: NSTemporaryDirectory(),
            isDirectory: true
        )
        let temporaryFileName = UUID().uuidString + "-" + fileURL.lastPathComponent
        let temporaryFileURL = temporaryDirectory.appending(path: temporaryFileName)

        let fileManager = FileManager.default
        do {
            try fileManager.copyItem(at: fileURL, to: temporaryFileURL)
            for suffix in ["-wal", "-shm"] {
                let sourceSidecar = URL(fileURLWithPath: fileURL.path + suffix)
                let destinationSidecar = URL(fileURLWithPath: temporaryFileURL.path + suffix)
                if fileManager.fileExists(atPath: sourceSidecar.path) {
                    try? fileManager.copyItem(at: sourceSidecar, to: destinationSidecar)
                }
            }
        } catch {
            removeTemporaryDatabase(at: temporaryFileURL)
            throw MigrationError.temporaryFileCopyFailed(error.localizedDescription)
        }

        return temporaryFileURL
    }

    nonisolated static func removeTemporaryDatabase(at fileURL: URL) {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: fileURL)
        for suffix in ["-wal", "-shm"] {
            try? fileManager.removeItem(at: URL(fileURLWithPath: fileURL.path + suffix))
        }
    }

    /// Opens a temporary SQLite copy read-only. If a copied `-wal` sidecar exists,
    /// omit `immutable=1` so SQLite reads uncheckpointed WAL frames.
    /// Caller must call `sqlite3_close_v2` when done.
    nonisolated static func openImmutableDatabase(at fileURL: URL) throws -> OpaquePointer {
        guard var components = URLComponents(url: fileURL, resolvingAgainstBaseURL: false) else {
            throw MigrationError.unableToOpenDatabase("无法构建临时数据库 URI")
        }

        let hasWALSidecar = FileManager.default.fileExists(atPath: fileURL.path + "-wal")
        if hasWALSidecar {
            components.queryItems = [
                URLQueryItem(name: "mode", value: "ro"),
            ]
        } else {
            components.queryItems = [
                URLQueryItem(name: "mode", value: "ro"),
                URLQueryItem(name: "immutable", value: "1"),
            ]
        }

        guard let databaseURI = components.string else {
            throw MigrationError.unableToOpenDatabase("无法生成临时数据库 URI")
        }

        var database: OpaquePointer?
        let openCode = sqlite3_open_v2(
            databaseURI,
            &database,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
            nil
        )

        guard openCode == SQLITE_OK, let database else {
            let message = database.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let database {
                sqlite3_close_v2(database)
            }
            throw MigrationError.unableToOpenDatabase(message)
        }

        return database
    }
}
