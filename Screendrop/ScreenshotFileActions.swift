//
//  ScreenshotFileActions.swift
//  Screendrop
//
//  Copying and exporting a finished screenshot. Encoding a large JPEG or HEIC
//  takes long enough to drop frames, so everything that encodes is async and
//  runs off the main actor.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ScreenshotFileActions {
    // MARK: - Clipboard

    static func copyImageToClipboard(from url: URL) throws {
        let isJPEG = UTType(filenameExtension: url.pathExtension)?.conforms(to: .jpeg) == true
        try copyImageToClipboard(
            from: url,
            dataType: isJPEG ? NSPasteboard.PasteboardType(UTType.jpeg.identifier) : .png
        )
    }

    static func copyPNGToClipboard(from url: URL) throws {
        try copyImageToClipboard(from: url, dataType: .png)
    }

    /// Writes several representations on one pasteboard item so that every
    /// kind of paste target finds one it understands:
    ///
    /// - the file itself, for terminals, editors and apps that paste files;
    /// - the encoded image, which most apps read;
    /// - TIFF, for older apps. It is tens of megabytes and slow to make, so
    ///   it is only promised, and made when something asks for it.
    private static func copyImageToClipboard(from url: URL, dataType: NSPasteboard.PasteboardType) throws {
        let imageData = try Data(contentsOf: url, options: .mappedIfSafe)
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(imageData, forType: dataType)
        item.setDataProvider(TIFFProvider(imageData: imageData), forTypes: [.tiff])

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
    }

    private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
        private let imageData: Data

        init(imageData: Data) {
            self.imageData = imageData
        }

        func pasteboard(
            _ pasteboard: NSPasteboard?,
            item: NSPasteboardItem,
            provideDataForType type: NSPasteboard.PasteboardType
        ) {
            guard type == .tiff,
                  let tiff = NSBitmapImageRep(data: imageData)?.tiffRepresentation
                    ?? NSImage(data: imageData)?.tiffRepresentation else { return }
            item.setData(tiff, forType: .tiff)
        }
    }

    // MARK: - Files

    @concurrent
    @discardableResult
    nonisolated static func saveToDefaultLocation(from url: URL) async throws -> URL {
        let directory = ScreendropPreferences.exportDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = FileReplacement.uniqueURL(for: exportFileName(for: url), in: directory)
        try write(from: url, to: destination, as: exportContentType)
        return destination
    }

    @concurrent
    nonisolated static func save(from sourceURL: URL, to destinationURL: URL) async throws {
        try write(from: sourceURL, to: destinationURL, as: exportContentType)
    }

    /// Updates a copy already saved elsewhere, keeping that file's format.
    @concurrent
    nonisolated static func replaceExistingExport(from sourceURL: URL, at destinationURL: URL) async throws {
        guard let type = UTType(filenameExtension: destinationURL.pathExtension).flatMap(exportType) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try write(from: sourceURL, to: destinationURL, as: type)
    }

    nonisolated static func exportFileName(for sourceURL: URL) -> String {
        sourceURL
            .deletingPathExtension()
            .appendingPathExtension(ScreendropPreferences.exportFormat.fileExtension)
            .lastPathComponent
    }

    nonisolated static var exportContentType: UTType {
        ScreendropPreferences.exportFormat.contentType
    }

    /// Copies when the file already is what was asked for, going by its bytes
    /// rather than its name, and encodes otherwise.
    nonisolated private static func write(from source: URL, to destination: URL, as type: UTType) throws {
        guard let image = CGImageSourceCreateWithURL(
            source as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let sourceType = (CGImageSourceGetType(image) as String?).flatMap(UTType.init).flatMap(exportType)
        if type == .png, sourceType == .png {
            try FileReplacement.copy(from: source, to: destination)
            return
        }

        try FileReplacement.write(to: destination) { staging in
            guard let output = CGImageDestinationCreateWithURL(
                staging as CFURL, type.identifier as CFString, 1, nil
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let options: [CFString: Any] = type == .png ? [:] : [
                kCGImageDestinationLossyCompressionQuality: ScreendropPreferences.compressionQuality
            ]
            CGImageDestinationAddImageFromSource(output, image, 0, options as CFDictionary)
            guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    nonisolated private static func exportType(_ type: UTType) -> UTType? {
        [UTType.png, .jpeg, .heic].first { type.conforms(to: $0) }
    }
}
