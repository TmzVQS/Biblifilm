import Foundation
import NetFS

/// Mounts a network share (a NAS) that holds library folders.
enum NetworkShare {
    /// Mounts `url` (smb://mac-mini.local/Medias) where macOS would: /Volumes/Medias. The password comes
    /// from the keychain, as when the share was first connected in the Finder; if there is none, macOS asks.
    /// Returns true when the share is mounted afterwards.
    @discardableResult
    static func mount(_ url: URL) -> Bool {
        var mountPoints: Unmanaged<CFArray>?
        let status = NetFSMountURLSync(url as CFURL, nil, nil, nil, nil, nil, &mountPoints)
        mountPoints?.release()
        return status == 0 || status == EEXIST
    }
}
