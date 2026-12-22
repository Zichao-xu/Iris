import Foundation
import Darwin

enum BackendLocator {
    static let makeMKVDownloadURL = URL(string: "https://www.makemkv.com/download/")!

    static var makeMKVLibraryCandidates: [URL] {
        let appRoots = [
            URL(fileURLWithPath: "/Applications/MakeMKV.app"),
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/MakeMKV.app")
        ]
        // MakeMKV has shipped the libaacs-compatible shim under both names.
        return appRoots.flatMap { root in
            ["libmmbd_new.dylib", "libmmbd.dylib"].map {
                root.appending(path: "Contents/lib/\($0)")
            }
        }
    }

    static var makeMKVLibrary: URL? {
        makeMKVLibraryCandidates.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    static var makeMKVApp: URL? {
        makeMKVLibrary?.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// MakeMKV ships ad-hoc signed and not notarized, so a copy installed from
    /// a browser download keeps its quarantine flag and Gatekeeper refuses to
    /// launch the makemkvcon helper that libmmbd spawns ("未打开 MakeMKV").
    static var isMakeMKVQuarantined: Bool {
        guard let app = makeMKVApp else { return false }
        return [app, app.appending(path: "Contents/MacOS/makemkvcon")].contains {
            getxattr($0.path, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
        }
    }

    /// Clears the quarantine flag the browser put on MakeMKV, the same thing
    /// as allowing it under 隐私与安全性. Only runs on an explicit user click.
    static func clearMakeMKVQuarantine() -> Bool {
        guard let app = makeMKVApp else { return false }
        var paths = [app.path]
        if let items = FileManager.default.enumerator(atPath: app.path) {
            for case let item as String in items {
                paths.append(app.appending(path: item).path)
            }
        }
        for path in paths {
            if removexattr(path, quarantineAttribute, XATTR_NOFOLLOW) != 0, errno != ENOATTR {
                return false
            }
        }
        return !isMakeMKVQuarantined
    }

    private static let quarantineAttribute = "com.apple.quarantine"

    /// Points libbluray at a user-installed MakeMKV backend. Safe to call
    /// repeatedly, so a backend installed while the app is running is picked
    /// up on the next disc scan.
    @discardableResult
    static func prepareMakeMKVIntegration() -> Bool {
        guard let source = makeMKVLibrary, !isMakeMKVQuarantined else {
            // A quarantined backend would only trigger Gatekeeper's alert when
            // libmmbd spawns makemkvcon; the blocker card explains it instead.
            unsetenv("LIBAACS_PATH")
            unsetenv("LIBBDPLUS_PATH")
            return false
        }

        // libbluray reads these variables when it opens an encrypted disc.
        // Pointing at the user-installed backend avoids modifying our signed app
        // bundle or copying MakeMKV components into it.
        // libbluray's macOS loader appends `.dylib` itself.
        let path = source.deletingPathExtension().path
        return setenv("LIBAACS_PATH", path, 1) == 0 &&
            setenv("LIBBDPLUS_PATH", path, 1) == 0
    }
}
