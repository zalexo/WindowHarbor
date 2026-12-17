import Foundation

enum ProfileFolder {
    /// File work shares the existing profile queue; Finder and error UI stay on main.
    static func prepareForOpening(at url: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        ProfileWork.queue.async {
            let result = Result { () throws -> URL in
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
                return url
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
