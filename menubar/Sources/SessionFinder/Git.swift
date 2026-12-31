import Foundation

struct GitInfo: Equatable {
    let repo: String
    let branch: String
}

/// Finds the repo and branch of a folder. A worktree reports its main repo's name.
final class GitReader {
    private var locations: [String: (head: String, root: String)?] = [:]

    func info(for cwd: String) -> GitInfo? {
        guard let found = location(for: cwd) else { return nil }
        let repo = (found.root as NSString).lastPathComponent
        guard let head = try? String(contentsOfFile: found.head, encoding: .utf8) else {
            // A repo can be mid-checkout; look it up again on the next refresh.
            locations[cwd] = nil
            return GitInfo(repo: repo, branch: "")
        }
        return GitInfo(repo: repo, branch: branch(head))
    }

    private func location(for cwd: String) -> (head: String, root: String)? {
        if let cached = locations[cwd] { return cached }
        var found: (head: String, root: String)?
        var dir = cwd
        while !dir.isEmpty && dir != "/" {
            let dotGit = "\(dir)/.git"
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDir) {
                found = isDir.boolValue ? ("\(dotGit)/HEAD", dir) : parseGitFile(dotGit, dir)
                break
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        locations[cwd] = .some(found)
        return found
    }

    private func parseGitFile(_ path: String, _ dir: String) -> (head: String, root: String)? {
        guard
            let text = try? String(contentsOfFile: path, encoding: .utf8),
            let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") })
        else { return nil }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let gitDir = target.hasPrefix("/") ? target : "\(dir)/\(target)"
        let root = gitDir.range(of: "/.git/worktrees/").map { String(gitDir[..<$0.lowerBound]) }
        return ("\(gitDir)/HEAD", root ?? dir)
    }

    private func branch(_ head: String) -> String {
        let text = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("ref: refs/heads/") { return String(text.dropFirst(16)) }
        if text.hasPrefix("ref: ") { return String(text.dropFirst(5)) }
        return String(text.prefix(7))
    }
}
