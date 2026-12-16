import SwiftUI
import UIKit
import VektorCore

/// Decodes an attachment's JPEG/PNG data asynchronously once per attachment ID,
/// preventing main-thread `UIImage(data:)` decoding on every SwiftUI body pass.
struct AttachmentThumbnailView: View {
  let attachment: ChatAttachment
  let size: CGFloat
  let cornerRadius: CGFloat

  @State private var decodedImage: UIImage?

  var body: some View {
    Group {
      if let decodedImage {
        Image(uiImage: decodedImage)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
      } else if attachment.data != nil {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .fill(VektorTheme.surfaceSecondary)
          .frame(width: size, height: size)
          .overlay {
            Image(systemName: "photo")
              .font(.caption)
              .foregroundStyle(VektorTheme.textSecondary)
          }
      } else {
        Label("Фото", systemImage: "photo")
          .font(VektorTypography.caption)
          .foregroundStyle(VektorTheme.textSecondary)
      }
    }
    .accessibilityLabel("Прикреплённое фото")
    .task(id: attachment.id) {
      guard let data = attachment.data else { return }
      let image = await Task.detached(priority: .userInitiated) {
        UIImage(data: data)
      }.value
      if !Task.isCancelled {
        decodedImage = image
      }
    }
  }
}

/// On-demand share sheet payload so Markdown export is computed only when tapped,
/// never inside SwiftUI `body` during list rendering or token streaming.
struct SharePayload: Identifiable {
  let id = UUID()
  let title: String
  let text: String
}

struct ActivityShareSheet: UIViewControllerRepresentable {
  let payload: SharePayload

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(
      activityItems: [payload.text],
      applicationActivities: nil
    )
    controller.setValue(payload.title, forKey: "subject")
    return controller
  }

  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
