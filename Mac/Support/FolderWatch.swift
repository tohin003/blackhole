import Foundation

/// Calls `onChange` on the main queue whenever an entry of a folder is added, removed or renamed. It is a file-system
/// event (a vnode source on the folder, opened for events only), so nothing runs while the folder stays as it is.
@MainActor
final class FolderWatch {
    private let source: DispatchSourceFileSystemObject

    /// Nil when the folder can't be opened (it doesn't exist, or isn't readable).
    init?(_ path: String, onChange: @escaping @MainActor () -> Void) {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename],
                                                           queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { onChange() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
