import Foundation
import CoreText

/// Process-local discovery. Importing fonts never installs them system-wide.
enum SubtitleFonts {
    static func names(in url: URL) throws -> [String] {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], !descriptors.isEmpty
        else { throw SubtitleDocument.Failure.unreadable }
        return Array(Set(descriptors.flatMap { descriptor in
            [kCTFontFamilyNameAttribute, kCTFontNameAttribute].compactMap { CTFontDescriptorCopyAttribute(descriptor, $0) as? String }
        })).sorted()
    }
    static func missing(_ requested: [String], imported: [SubtitleFontAsset]) -> [String] {
        let importedNames = Set(imported.flatMap(\.names).map { $0.lowercased() })
        return requested.filter { raw in
            let name = raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
            if importedNames.contains(name.lowercased()) { return false }
            // Exact family matching prevents CTFontCreateWithName's silent fallback.
            for attribute in [kCTFontFamilyNameAttribute, kCTFontNameAttribute] {
                let descriptor = CTFontDescriptorCreateWithAttributes([attribute: name] as CFDictionary)
                if CTFontDescriptorCreateMatchingFontDescriptor(descriptor, Set([attribute]) as CFSet) != nil { return false }
            }
            return true
        }
    }
}
