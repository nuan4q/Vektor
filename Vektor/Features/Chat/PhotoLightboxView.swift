import SwiftUI
import UIKit
import VektorCore

/// Fullscreen photo viewer with pinch-to-zoom (1x–5x), double-tap zoom,
/// panning, swipe-down dismiss, share, and "Сохранить в Фото".
struct PhotoLightboxView: View {
  let imageData: Data

  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var uiImage: UIImage?
  @State private var scale: CGFloat = 1.0
  @State private var lastScale: CGFloat = 1.0
  @State private var offset: CGSize = .zero
  @State private var lastOffset: CGSize = .zero
  @State private var savedBanner: String?

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()

      if let uiImage {
        Image(uiImage: uiImage)
          .resizable()
          .scaledToFit()
          .scaleEffect(scale)
          .offset(offset)
          .gesture(
            MagnificationGesture()
              .onChanged { value in
                scale = min(5.0, max(1.0, lastScale * value))
              }
              .onEnded { _ in
                lastScale = scale
                if scale <= 1.02 {
                  resetTransform()
                }
              }
          )
          .simultaneousGesture(
            DragGesture()
              .onChanged { value in
                if scale > 1.05 {
                  offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                  )
                } else if value.translation.height > 0 {
                  offset = CGSize(width: 0, height: value.translation.height)
                }
              }
              .onEnded { value in
                if scale > 1.05 {
                  lastOffset = offset
                } else if value.translation.height > 120 {
                  dismiss()
                } else {
                  withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                    offset = .zero
                  }
                }
              }
          )
          .onTapGesture(count: 2) {
            withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
              if scale > 1.2 {
                scale = 1.0
                lastScale = 1.0
                offset = .zero
                lastOffset = .zero
              } else {
                scale = 2.5
                lastScale = 2.5
              }
            }
          }
      } else {
        ProgressView()
          .tint(.white)
      }

      VStack {
        HStack {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.body.weight(.semibold))
              .foregroundStyle(.white)
              .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
              .background(.white.opacity(0.16), in: Circle())
          }
          .accessibilityLabel("Закрыть")

          Spacer()

          if let uiImage {
            HStack(spacing: 10) {
              Button {
                saveToPhotos(uiImage)
              } label: {
                Image(systemName: "square.and.arrow.down")
                  .font(.body.weight(.semibold))
                  .foregroundStyle(.white)
                  .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
                  .background(.white.opacity(0.16), in: Circle())
              }
              .accessibilityLabel("Сохранить в Фото")

              ShareLink(item: Image(uiImage: uiImage), preview: SharePreview("Фото из Vektor", image: Image(uiImage: uiImage))) {
                Image(systemName: "square.and.arrow.up")
                  .font(.body.weight(.semibold))
                  .foregroundStyle(.white)
                  .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
                  .background(.white.opacity(0.16), in: Circle())
              }
              .accessibilityLabel("Поделиться фото")
            }
          }
        }
        .padding(.horizontal, VektorTheme.Spacing.m)
        .padding(.top, VektorTheme.Spacing.s)

        Spacer()

        if let savedBanner {
          Text(savedBanner)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.black.opacity(0.75), in: Capsule())
            .padding(.bottom, VektorTheme.Spacing.l)
            .transition(.opacity)
        }
      }
    }
    .task {
      let data = imageData
      let decoded = await Task.detached(priority: .userInitiated) {
        UIImage(data: data)
      }.value
      uiImage = decoded
    }
  }

  private func resetTransform() {
    withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
      scale = 1.0
      lastScale = 1.0
      offset = .zero
      lastOffset = .zero
    }
  }

  private func saveToPhotos(_ image: UIImage) {
    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
    withAnimation {
      savedBanner = "Сохранено в Фото"
    }
    Task {
      try? await Task.sleep(nanoseconds: 1_800_000_000)
      withAnimation {
        savedBanner = nil
      }
    }
  }
}
