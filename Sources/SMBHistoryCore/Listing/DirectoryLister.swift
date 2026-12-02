import Foundation

/// Lists a directory with one bulk call (`getattrlistbulk`), so an SMB mount
/// answers with a single round trip instead of one per file.
public enum DirectoryLister {
    /// Live entries of `directory`, sorted by name. Names starting with "." are left out
    /// unless `includeHidden`.
    public static func list(_ directory: URL, includeHidden: Bool = false) throws -> [Entry] {
        try bulkList(directory, includeHidden: includeHidden).map { record in
            record.entry(in: directory, name: record.name, kind: .live)
        }
    }

    /// The raw listing, sorted by name; `accessed` is what the trash reader needs.
    static func bulkList(_ directory: URL, includeHidden: Bool) throws -> [Record] {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw historyError(errno) }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        for bit in [ATTR_CMN_ERROR, ATTR_CMN_NAME, ATTR_CMN_OBJTYPE, ATTR_CMN_MODTIME,
                    ATTR_CMN_CHGTIME, ATTR_CMN_ACCTIME, ATTR_CMN_FILEID] {
            request.commonattr |= attrgroup_t(bit)
        }
        request.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var records: [Record] = []
        while true {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count < 0 { throw historyError(errno) }
            if count == 0 { break }
            var cursor = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(cursor.loadUnaligned(as: UInt32.self))
                if let record = try Record.parse(cursor, includeHidden: includeHidden) { records.append(record) }
                cursor += length
            }
        }
        return records.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    struct Record {
        let name: String
        let isDirectory: Bool
        let size: Int64
        let modified: Date
        let changed: Date
        let accessed: Date
        let fileID: UInt64

        func entry(in directory: URL, name: String, kind: EntryKind) -> Entry {
            Entry(url: directory.appendingPathComponent(self.name, isDirectory: isDirectory), name: name,
                  isDirectory: isDirectory, size: size, modified: modified, changed: changed, fileID: fileID, kind: kind)
        }

        /// Decodes one record: length, returned set, [error], name reference, then the fixed
        /// fields in attribute-bit order. Only attributes in the returned set are packed.
        static func parse(_ start: UnsafeRawPointer, includeHidden: Bool) throws -> Record? {
            var p = start + 4
            let returned = p.loadUnaligned(as: attribute_set_t.self)
            p += MemoryLayout<attribute_set_t>.size
            if returned.commonattr & attrgroup_t(ATTR_CMN_ERROR) != 0 {
                let error = Int32(bitPattern: p.loadUnaligned(as: UInt32.self))
                // An entry that vanished between listing and reading its attributes is skipped.
                if error == ENOENT { return nil }
                if error != 0 { throw historyError(error) }
                p += 4
            }
            let nameRef = p
            let nameOffset = Int(p.loadUnaligned(as: Int32.self))
            p += MemoryLayout<attrreference_t>.size
            let name = String(cString: (nameRef + nameOffset).assumingMemoryBound(to: CChar.self))
            if !includeHidden, name.hasPrefix(".") { return nil }

            let type = p.loadUnaligned(as: UInt32.self)
            p += 4
            func time() -> Date {
                let ts = p.loadUnaligned(as: timespec.self)
                p += MemoryLayout<timespec>.size
                return Date(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1e9)
            }
            let modified = time()
            let changed = time()
            let accessed = time()
            let fileID = p.loadUnaligned(as: UInt64.self)
            p += 8
            let isDirectory = type == UInt32(VDIR.rawValue)
            // Directories carry no data length.
            let size = returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 ? p.loadUnaligned(as: Int64.self) : 0
            return Record(name: name, isDirectory: isDirectory, size: size, modified: modified,
                          changed: changed, accessed: accessed, fileID: fileID)
        }
    }

    static func historyError(_ code: Int32) -> HistoryError {
        switch code {
        case ENOENT, ENOTDIR: .notPresent
        case EACCES, EPERM: .denied
        case ENOTCONN, ETIMEDOUT, EHOSTUNREACH, EIO, ENXIO, ENODEV: .disconnected
        default: .failed(String(cString: strerror(code)))
        }
    }
}
