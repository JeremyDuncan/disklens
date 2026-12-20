import Foundation

public struct SensitiveFile: Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case passwords = "Passwords and recovery codes", keys = "Private keys and app secrets"
        case identity = "Identity documents", financial = "Tax and financial documents"
    }
    public let item: CleanupItem
    public let kind: Kind
    /// Why it was listed. Never includes the secret itself.
    public let reason: String
    public var id: String { item.path }
}

/// Finds files that would hurt if they leaked, by name and, for small text files, by content.
public enum SensitiveFinder {
    private static let images: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff"]
    private static let documents: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "csv", "tsv", "txt", "rtf", "md", "pages", "numbers", "zip"]
    private static let text: Set<String> = ["txt", "csv", "tsv", "md", "rtf"]
    /// Downloaded code is full of sample keys and test data.
    private static let codeFolders = ["/vendor/", "/Pods/", "/target/", "/venv/", "/site-packages/", "/dist/"]
    private static let readLimit = 1_000_000

    public static func find(in tree: FileTree, home: String = NSHomeDirectory()) -> [SensitiveFile] {
        var result: [SensitiveFile] = []
        for id in tree.personalFiles(minSize: 1) {
            if Task.isCancelled { return [] }
            let entry = tree.entry(id)
            guard mightMatter(entry.name) else { continue }
            let path = tree.path(of: id)
            guard !codeFolders.contains(where: path.contains), TrashPolicy.refusal(for: path, home: home) == nil,
                  let (kind, reason) = classify(name: entry.name, read: { contents(path) }) else { continue }
            result.append(SensitiveFile(item: CleanupItem(path: path, size: entry.size, fileCount: 1, lastChanged: entry.modified ?? .distantPast),
                                        kind: kind, reason: reason))
        }
        for name in [".zsh_history", ".bash_history"] {
            let path = home + "/" + name
            guard let text = contents(path, limit: 20_000_000), TrashPolicy.refusal(for: path, home: home) == nil else { continue }
            let lines = text.split(separator: "\n").count { matches(commandSecret, String($0)) || matches(token, String($0)) }
            if lines > 0 {
                var info = stat()
                lstat(path, &info)
                result.append(SensitiveFile(item: CleanupItem(path: path, size: Int64(info.st_blocks) * 512, fileCount: 1,
                                                              lastChanged: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))),
                                            kind: .passwords, reason: "\(lines) \(lines == 1 ? "command" : "commands") may contain a password or key"))
            }
        }
        return result.sorted { $0.item.lastChanged > $1.item.lastChanged }
    }

    private static func mightMatter(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return images.contains(ext) || documents.contains(ext) || ext.hasPrefix("tax20") || isEnvironment(name)
            || ["pem", "key", "ppk", "p12", "pfx", "jks", "keystore"].contains(ext) || name.hasPrefix("id_")
    }

    private static func isEnvironment(_ name: String) -> Bool {
        name == ".env" || name.hasPrefix(".env.") && !["example", "sample", "template", "dist", "test"].contains { name.contains($0) }
    }

    static func classify(name: String, read: () -> String?) -> (SensitiveFile.Kind, String)? {
        let ext = (name as NSString).pathExtension.lowercased()
        let words = " " + (name as NSString).deletingPathExtension.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
        func named(_ phrases: [String]) -> Bool { phrases.contains { words.contains(" \($0) ") } }

        if isEnvironment(name) {
            return read().map { matches(environmentSecret, $0) } == true ? (.keys, "App settings containing a key or password") : nil
        }
        if ["p12", "pfx", "jks", "keystore"].contains(ext) { return (.keys, "Holds a certificate with its private key") }
        if ["pem", "key", "ppk"].contains(ext) || name.hasPrefix("id_") && ext.isEmpty {
            guard let text = read(), text.contains("PRIVATE KEY-----") || text.hasPrefix("PuTTY-User-Key-File") else { return nil }
            return (.keys, "Contains a private key")
        }
        if ext.hasPrefix("tax20") { return (.financial, "Tax software file") }
        let isImage = images.contains(ext)
        guard isImage || documents.contains(ext) else { return nil }

        if named(["recovery code", "recovery codes", "recovery key", "backup codes", "seed phrase", "emergency kit"]) {
            return (.passwords, "Name suggests recovery codes")
        }
        if !isImage, named(["password", "passwords", "passcodes", "bitwarden export", "lastpass export", "logins"]) {
            return (.passwords, "Name suggests passwords")
        }
        if named(["passport", "driver license", "drivers license", "driver s license", "driving licence", "driving license",
                  "social security", "ssn", "birth certificate", "green card"]) {
            return (.identity, "Name suggests an identity document")
        }
        if named(["w2", "w 2", "tax return", "tax returns", "turbotax", "paystub", "pay stub", "payslip", "bank statement"])
            || !isImage && named(["1040", "1098", "1099"]) {
            return (.financial, "Name suggests a tax or financial document")
        }

        guard text.contains(ext), let content = read() else { return nil }
        if ext == "csv" || ext == "tsv", let header = content.split(whereSeparator: \.isNewline).first?.lowercased(),
           header.contains("password"), ["user", "url", "login", "email"].contains(where: header.contains) {
            return (.passwords, "A list with a password column")
        }
        if content.contains("PRIVATE KEY-----") { return (.keys, "Contains a private key") }
        if matches(token, content) { return (.keys, "Contains what looks like an access key") }
        if matches(socialSecurity, content) { return (.identity, "Contains what looks like a Social Security number") }
        return nil
    }

    /// Nil for large files and for files whose contents are only in the cloud, which reading would download.
    private static func contents(_ path: String, limit: Int = readLimit) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0,
              info.st_size <= limit, let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }
    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static let token = regex(#"\b(AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{40,}|sk-[A-Za-z0-9_-]{32,}|[sr]k_live_[A-Za-z0-9]{20,}|xox[abprs]-[A-Za-z0-9-]{20,})"#)
    private static let socialSecurity = regex(#"(?<![\d-])(?!000|666|9\d\d)\d{3}-(?!00)\d\d-(?!0000)\d{4}(?![\d-])"#)
    private static let environmentSecret = regex(#"^\s*(export\s+)?\w*(KEY|SECRET|TOKEN|PASSWORD|PASSWD)\w*[ \t]*=[ \t]*["']?[^\s"'$#]{8,}"#, [.anchorsMatchLines, .caseInsensitive])
    private static let commandSecret = regex(#"(--?password[= ]["']?[^\s"'$-]|\b\w*(_KEY|SECRET|TOKEN|PASSWORD)=["']?[^\s"'$]{8,}|Authorization: *(Bearer|Basic) +[^\s"'$]{8,}|\w+://[^\s/:@]+:[^\s/@$]+@)"#, .caseInsensitive)
}
