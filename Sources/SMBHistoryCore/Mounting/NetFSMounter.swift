import Foundation
import NetFS

/// Mounts a capture through NetFS on a fresh session, hidden and read-only.
public struct NetFSMounter: SnapshotMounting {
    public init() {}

    public func mount(share: Share, capture: Capture, at mountPoint: URL) async throws {
        let rc: Int32 = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let open: NSMutableDictionary = [kNAUIOptionKey: kNAUIOptionNoUI, kNetFSForceNewSessionKey: true]
                let mount: NSMutableDictionary = [
                    kNetFSMountAtMountDirKey: true,
                    kNetFSSoftMountKey: true,
                    kNetFSMountFlagsKey: Int(MNT_DONTBROWSE | MNT_RDONLY),
                    "SMBSnapshotTimeMount": capture.token,
                ]
                var mounts: Unmanaged<CFArray>?
                let rc = NetFSMountURLSync(share.remountURL as CFURL, mountPoint as CFURL, nil, nil, open, mount, &mounts)
                mounts?.release()
                continuation.resume(returning: rc)
            }
        }
        if let error = Self.historyError(forMountReturn: rc) { throw error }
    }

    public func unmount(_ mountPoint: URL) async throws {
        let path = mountPoint.path
        let (rc, err): (Int32, Int32) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let rc = Darwin.unmount(path, MNT_FORCE)
                continuation.resume(returning: (rc, errno))
            }
        }
        // EINVAL: not a mount point; ENOENT: already gone.
        if rc != 0, err != EINVAL, err != ENOENT { throw HistoryError.failed("unmount failed: \(err)") }
    }

    /// Maps a NetFS return code (an errno) to the error the window shows; nil for success.
    static func historyError(forMountReturn rc: Int32) -> HistoryError? {
        switch rc {
        case 0: nil
        case 12, ENOENT: .expired
        case EACCES, EPERM, EAUTH: .denied
        case ENOTCONN, EHOSTUNREACH, ETIMEDOUT, ENETDOWN, EHOSTDOWN: .disconnected
        default: .failed("mount failed: \(rc)")
        }
    }
}
