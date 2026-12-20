import Foundation

public enum FileCategory: UInt8, CaseIterable, Identifiable, Sendable {
    case video, archive, image, audio, document, code, app, system, other

    public var id: UInt8 { rawValue }

    public var title: String {
        switch self {
        case .video: "Video"
        case .archive: "Archives & disk images"
        case .image: "Images"
        case .audio: "Audio"
        case .document: "Documents"
        case .code: "Code & projects"
        case .app: "Apps & binaries"
        case .system: "Databases & caches"
        case .other: "Other"
        }
    }
}

/// A lowercased file extension of up to 8 bytes packed into an integer, so that
/// classifying millions of files needs no string allocation.
public struct PackedExtension: Hashable, Sendable {
    public let raw: UInt64

    public static let none = PackedExtension(raw: 0)

    init(raw: UInt64) { self.raw = raw }

    init(_ string: String) {
        var value: UInt64 = 0
        for byte in string.utf8.prefix(8) { value = value << 8 | UInt64(byte) }
        raw = value
    }

    init(fileName: UnsafeBufferPointer<UInt8>) {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        var index = fileName.count - 1
        // A dot at position 0 marks a hidden file, not an extension.
        while index > 0 {
            var byte = fileName[index]
            if byte == 0x2E {
                raw = value
                return
            }
            if shift == 64 || byte == 0x20 { break }
            if byte >= 0x41 && byte <= 0x5A { byte += 0x20 }
            value |= UInt64(byte) << shift
            shift += 8
            index -= 1
        }
        raw = 0
    }

    public var text: String {
        var bytes: [UInt8] = []
        var value = raw
        while value != 0 {
            bytes.append(UInt8(value & 0xFF))
            value >>= 8
        }
        return String(decoding: bytes.reversed(), as: UTF8.self)
    }
}

enum Classifier {
    static let byExtension: [PackedExtension: FileCategory] = {
        let groups: [(FileCategory, String)] = [
            (.video, "mp4 mov m4v mkv avi webm wmv flv mpg mpeg mts m2ts 3gp vob braw r3d insv"),
            (.archive, "zip gz tgz bz2 xz zst 7z rar tar dmg iso pkg xip img sparseimage ipsw ipa apk jar war cab deb rpm lz4 br crate gem whl qcow2 vmdk vdi vhd vhdx raw"),
            (.image, "jpg jpeg png gif heic heif tif tiff bmp webp avif svg icns ico psd psb ai dng cr2 cr3 nef arw raf orf rw2 sketch fig xcf exr hdr ktx car"),
            (.audio, "mp3 m4a aac wav aif aiff flac ogg opus wma alac caf mid midi m4b aup3 band logicx"),
            (.document, "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf md markdown csv tsv epub mobi odt ods odp tex eml emlx html htm ics vcf"),
            (.code, "swift c h m mm cc cpp hpp cxx rs go rb py pyc js mjs cjs ts tsx jsx java kt kts class php cs scala lua pl sh zsh bash css scss sass less vue svelte json json5 yml yaml toml xml plist sql map lock proto graphql erb haml slim ipynb gradle cmake pack idx wasm stl 3mf step gcode blend"),
            (.app, "app dylib so a o exe dll framework kext bundle bin node rlib rmeta swiftmodule swiftdoc pcm strings nib loctable ttf otf ttc woff woff2"),
            (.system, "db sqlite sqlite3 sqlitedb db-wal db-shm store wal shm ldb sst log cache tmp dat data ibd mdb realm asar mem vmem gguf onnx pt pth mlmodel mlpackag safetens"),
        ]
        var map: [PackedExtension: FileCategory] = [:]
        for (category, list) in groups {
            for ext in list.split(separator: " ") { map[PackedExtension(String(ext))] = category }
        }
        return map
    }()

    /// Files with no recognizable extension take the meaning of the folder they live in.
    static func fallback(directory name: UnsafeBufferPointer<UInt8>, inherited: FileCategory) -> FileCategory {
        if let category = byDirectoryExtension[PackedExtension(fileName: name)] { return category }
        guard name.count <= 16 else { return inherited }
        return byDirectoryName[String(decoding: name, as: UTF8.self)] ?? inherited
    }

    private static let byDirectoryExtension: [PackedExtension: FileCategory] = [
        PackedExtension("app"): .app, PackedExtension("bundle"): .app,
        PackedExtension("xpc"): .app, PackedExtension("kext"): .app, PackedExtension("appex"): .app,
    ]
    private static let byDirectoryName: [String: FileCategory] = [
        ".git": .code, "node_modules": .code, "DerivedData": .code,
        "Caches": .system, ".cache": .system, "Logs": .system,
        "Frameworks": .app, "bin": .app,
    ]
}
