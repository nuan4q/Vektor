import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Prepares a photo for the wire without ever decoding a full bitmap into RAM.
///
/// `CGImageSourceCreateThumbnailAtIndex` decodes at the target size, so a 48 MP photo
/// costs a 1280 px buffer rather than 190 MB. The re-encoded JPEG is written with a
/// single quality property and nothing else, which drops EXIF, GPS, and maker notes.
public enum ImagePreprocessor {
  public struct PreparedImage: Sendable, Equatable {
    public var jpegData: Data
    public var pixelWidth: Int
    public var pixelHeight: Int

    public var byteCount: Int { jpegData.count }
  }

  public enum PreparationError: Error, LocalizedError {
    case unreadableSource
    case thumbnailFailed
    case encodingFailed

    public var errorDescription: String? {
      switch self {
      case .unreadableSource: return "This image cannot be read."
      case .thumbnailFailed: return "This image cannot be resized."
      case .encodingFailed: return "This image cannot be compressed."
      }
    }
  }

  public static let defaultMaxDimension: CGFloat = 1280
  public static let defaultQuality: CGFloat = 0.65

  public static func prepareJPEG(
    from data: Data,
    maxDimension: CGFloat = defaultMaxDimension,
    quality: CGFloat = defaultQuality
  ) throws -> PreparedImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      throw PreparationError.unreadableSource
    }
    return try prepare(source: source, maxDimension: maxDimension, quality: quality)
  }

  public static func prepareJPEG(
    from url: URL,
    maxDimension: CGFloat = defaultMaxDimension,
    quality: CGFloat = defaultQuality
  ) throws -> PreparedImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      throw PreparationError.unreadableSource
    }
    return try prepare(source: source, maxDimension: maxDimension, quality: quality)
  }

  private static func prepare(source: CGImageSource, maxDimension: CGFloat, quality: CGFloat) throws -> PreparedImage {
    let thumbnailOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(64, maxDimension),
      kCGImageSourceShouldCacheImmediately: false,
    ]
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
      throw PreparationError.thumbnailFailed
    }

    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      output as CFMutableData,
      UTType.jpeg.identifier as CFString,
      1,
      nil
    ) else {
      throw PreparationError.encodingFailed
    }

    // Only the compression quality is written: no original metadata dictionary is
    // carried over, which is what removes GPS and EXIF.
    let properties: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: quality
    ]
    CGImageDestinationAddImage(destination, thumbnail, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw PreparationError.encodingFailed
    }

    return PreparedImage(
      jpegData: output as Data,
      pixelWidth: thumbnail.width,
      pixelHeight: thumbnail.height
    )
  }

  /// Converts a prepared image into the attachment stored with the message.
  public static func attachment(from prepared: PreparedImage) -> ChatAttachment {
    ChatAttachment(
      mimeType: "image/jpeg",
      base64: prepared.jpegData.base64EncodedString(),
      pixelWidth: prepared.pixelWidth,
      pixelHeight: prepared.pixelHeight,
      byteCount: prepared.byteCount
    )
  }
}
