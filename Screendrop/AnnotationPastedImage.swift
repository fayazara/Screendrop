//
//  AnnotationPastedImage.swift
//  Screendrop
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Reads an image off the pasteboard for the annotation editor's Command-V.
///
/// A Finder copy carries the file's icon as TIFF next to its URL, so file URLs are read first, and
/// a copied file that isn't an image pastes nothing rather than its icon. PNG and JPEG bytes are
/// kept as they are; anything else (TIFF from Preview, HEIC, rotated JPEGs) is re-encoded as PNG
/// with its orientation applied, so stored bytes always decode upright at their pixel size.
enum AnnotationPastedImage {
    struct Payload {
        var data: Data
        var pixelSize: CGSize
    }

    static func read(from pasteboard: NSPasteboard) throws -> Payload? {
        let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) {
            var imageOptions = fileOptions
            imageOptions[.urlReadingContentsConformToTypes] = [UTType.image.identifier]
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: imageOptions) as? [URL] ?? []
            guard let url = urls.first else { return nil }
            return try normalized(Data(contentsOf: url))
        }

        let types: [NSPasteboard.PasteboardType] = [
            .png,
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.heic.identifier),
            .tiff,
        ]
        // Request one representation at a time: asking for TIFF can itself decode the source.
        for type in types {
            if let data = pasteboard.data(forType: type), let payload = try normalized(data) {
                return payload
            }
        }
        return nil
    }

    private static func normalized(_ data: Data) throws -> Payload? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        guard AnnoImageCache.allowsSource(width: width, height: height) else {
            throw CocoaError(.fileReadTooLarge, userInfo: [
                NSLocalizedDescriptionKey: "Paste an image up to 32 megapixels and 16,384 pixels per side."
            ])
        }

        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let type = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
        if orientation == 1, let type, type == .png || type == .jpeg {
            return Payload(data: data, pixelSize: CGSize(width: width, height: height))
        }

        // A full-size thumbnail is the ImageIO way to get the pixels with orientation applied.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Payload(data: output as Data, pixelSize: CGSize(width: image.width, height: image.height))
    }
}
