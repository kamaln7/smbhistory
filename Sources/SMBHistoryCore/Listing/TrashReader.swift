import Foundation

/// Reads the share's Samba recycle repository (`keeptree`, `versions`, `touch`).
public enum TrashReader {
    /// The folder at the share root where Samba's recycle module keeps deleted items, by convention.
    public static let repository = ".recycle"

    /// Whether `<root>/<repository>` is a directory.
    public static func exists(root: URL, repository: String = TrashReader.repository) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(repository).path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// The items the trash holds for the folder `relativePath` ("" = share root).
    /// The deletion time is the file's access time; directories have none.
    /// A missing trash or folder gives []. Sorted by name, newest deletion first.
    public static func deleted(root: URL, relativePath: String, repository: String = TrashReader.repository) throws -> [Entry] {
        let directory = self.directory(root: root, relativePath: relativePath, repository: repository)
        do {
            return entries(try DirectoryLister.bulkList(directory, includeHidden: true), in: directory)
        } catch HistoryError.notPresent {
            return []
        }
    }

    /// Where the trash keeps what was deleted from the folder `relativePath`.
    static func directory(root: URL, relativePath: String, repository: String = TrashReader.repository) -> URL {
        var directory = root.appendingPathComponent(repository, isDirectory: true)
        for component in relativePath.split(separator: "/") {
            directory.appendPathComponent(String(component), isDirectory: true)
        }
        return directory
    }

    /// The deleted items a full listing (hidden names included) of a trash folder stands for.
    static func entries(_ records: [DirectoryLister.Record], in directory: URL) -> [Entry] {
        let entries = records.map { record -> Entry in
            record.entry(in: directory, name: originalName(record.name), kind: .deleted(at: record.isDirectory ? nil : record.accessed))
        }
        return entries
            .filter { !$0.name.hasPrefix(".") }
            .sorted { a, b in
                switch a.name.localizedStandardCompare(b.name) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: deletionTime(a) > deletionTime(b)
                }
            }
    }

    private static func deletionTime(_ entry: Entry) -> Date {
        if case .deleted(let at?) = entry.kind { at } else { .distantPast }
    }

    /// Strips the `Copy #N of ` prefix Samba adds to a repeated deletion.
    static func originalName(_ stored: String) -> String {
        guard stored.hasPrefix("Copy #"), let range = stored.range(of: #"^Copy #\d+ of "#, options: .regularExpression)
        else { return stored }
        return String(stored[range.upperBound...])
    }
}
