import Foundation
import CoreText
import UIKit

struct CustomFontRecord: Codable, Identifiable, Hashable {
    var id: String { fileName }
    var displayName: String
    var postScriptName: String
    var fileName: String
}

/// Manages user-imported `.ttf` / `.otf` / `.ttc` fonts stored in Application Support
/// and registers them dynamically with CoreText at launch and upon import.
final class CustomFontManager {
    static let shared = CustomFontManager()

    private let fileManager = FileManager.default
    private let fontsDirectory: URL
    private let manifestURL: URL

    private(set) var fonts: [CustomFontRecord] = []

    private init() {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let base = appSupport.appendingPathComponent("InkSourceReader", isDirectory: true)
        self.fontsDirectory = base.appendingPathComponent("Fonts", isDirectory: true)
        self.manifestURL = base.appendingPathComponent("custom_fonts.json")
        try? fileManager.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
        loadAndRegisterAll()
    }

    func loadAndRegisterAll() {
        if let data = try? Data(contentsOf: manifestURL),
           let saved = try? JSONDecoder().decode([CustomFontRecord].self, from: data) {
            fonts = saved
        } else {
            fonts = []
        }

        for record in fonts {
            let url = fontsDirectory.appendingPathComponent(record.fileName)
            if fileManager.fileExists(atPath: url.path) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    @discardableResult
    func importFont(from sourceURL: URL) throws -> CustomFontRecord {
        let ext = sourceURL.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else {
            throw NSError(domain: "CustomFontManager", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "仅支持 .ttf / .otf / .ttc 格式的字体文件"
            ])
        }

        let fileName = sourceURL.lastPathComponent
        let destURL = fontsDirectory.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: destURL.path) {
            try fileManager.removeItem(at: destURL)
        }
        try fileManager.copyItem(at: sourceURL, to: destURL)

        var errorRef: Unmanaged<CFError>?
        CTFontManagerRegisterFontsForURL(destURL as CFURL, .process, &errorRef)

        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(destURL as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first,
              let psName = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String else {
            try? fileManager.removeItem(at: destURL)
            throw NSError(domain: "CustomFontManager", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "无法解析字体信息，请确认文件未损坏"
            ])
        }

        let displayName = (CTFontDescriptorCopyAttribute(first, kCTFontDisplayNameAttribute) as? String)
            ?? sourceURL.deletingPathExtension().lastPathComponent

        let record = CustomFontRecord(
            displayName: displayName,
            postScriptName: psName,
            fileName: fileName
        )

        fonts.removeAll { $0.fileName == fileName || $0.postScriptName == psName }
        fonts.append(record)
        saveManifest()
        return record
    }

    func deleteFont(_ record: CustomFontRecord) {
        let url = fontsDirectory.appendingPathComponent(record.fileName)
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        try? fileManager.removeItem(at: url)
        fonts.removeAll { $0.id == record.id }
        saveManifest()
    }

    private func saveManifest() {
        if let data = try? JSONEncoder().encode(fonts) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }
}
