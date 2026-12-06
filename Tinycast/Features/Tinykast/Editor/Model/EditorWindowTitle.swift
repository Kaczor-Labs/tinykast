import Foundation

/// A window's title: the file name, with its folder once two open windows share that name.
enum EditorWindowTitle {
    static func titles(forPaths paths: [String]) -> [String] {
        let names = paths.map { ($0 as NSString).lastPathComponent }
        return zip(paths, names).map { path, name in
            guard names.filter({ $0 == name }).count > 1 else { return name }
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return folder.isEmpty ? name : "\(name) — \(folder)"
        }
    }
}
