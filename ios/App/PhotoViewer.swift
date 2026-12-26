import SwiftUI

/// The full-screen photo viewer (PhotoViewerActivity): photos on black, swiped one by one,
/// pinch to zoom from 1x to 4x and drag to pan, double tap to toggle. A scrim at the top
/// holds the close button and "2 / 5" when there is more than one photo.
struct PhotoViewer: View {
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject var s: Store
  private let pages: [PhotoViewerPage]
  @State private var index: Int

  /// One photo already in memory (a scan result).
  init(image: UIImage) {
    pages = [.image(image)]
    _index = State(initialValue: 0)
  }

  /// Photos on disk, opened on `start`.
  init(files: [URL], start: Int = 0) {
    pages = files.map { .file($0) }
    _index = State(initialValue: min(max(0, start), max(0, files.count - 1)))
  }

  var body: some View {
    ZStack(alignment: .top) {
      Color.black.ignoresSafeArea()
      TabView(selection: $index) {
        ForEach(Array(pages.enumerated()), id: \.offset) { offset, page in
          PhotoZoomPage(page: page).tag(offset)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .ignoresSafeArea()
      topBar
    }
    .preferredColorScheme(.dark)
  }

  private var topBar: some View {
    HStack(spacing: Space.md) {
      Button {
        dismiss()
      } label: {
        Icon("ic_close", size: 22).foregroundStyle(Color.white).frame(width: 44, height: 44)
      }
      .glassCapsule(interactive: true)
      .accessibilityLabel(Text(s.r("close")))
      .accessibilityIdentifier("photoClose")
      if pages.count > 1 {
        Text(s.r("photo_viewer_indicator", index + 1, pages.count))
          .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(Color.white)
      }
      Spacer()
    }
    .padding(.horizontal, Space.gutter).padding(.bottom, Space.md)
    .background(
      tone("camera_control_scrim").ignoresSafeArea(edges: .top)
    )
  }
}

/// A page of the viewer: a photo in memory or a file read when the page shows.
enum PhotoViewerPage {
  case image(UIImage)
  case file(URL)
}

/// One zoomable photo.
struct PhotoZoomPage: View {
  @EnvironmentObject var s: Store
  let page: PhotoViewerPage
  @State private var image: UIImage?
  @State private var scale: CGFloat = 1
  @State private var settled: CGFloat = 1
  @State private var offset = CGSize.zero
  @State private var dragged = CGSize.zero

  var body: some View {
    ZStack {
      if let image {
        Image(uiImage: image).resizable().scaledToFit()
          .scaleEffect(scale).offset(offset)
          .gesture(
            MagnifyGesture()
              .onChanged { scale = max(1, min(4, settled * $0.magnification)) }
              .onEnded { _ in
                settled = scale
                if scale == 1 { reset() }
              }
          )
          .simultaneousGesture(
            DragGesture(minimumDistance: scale > 1 ? 0 : 30)
              .onChanged { if scale > 1 { offset = pan($0.translation) } }
              .onEnded { _ in dragged = offset }
          )
          .onTapGesture(count: 2) {
            withAnimation {
              if scale > 1 {
                reset()
              } else {
                scale = 2.5
                settled = 2.5
              }
            }
          }
          .accessibilityLabel(Text(s.r("photo_entry")))
          .accessibilityAddTraits(.isImage)
      } else {
        ProgressView().tint(Color.white)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task { await load() }
  }

  private func load() async {
    switch page {
    case .image(let shown): image = shown
    case .file(let url):
      image = await Task.detached(priority: .userInitiated) {
        UIImage(contentsOfFile: url.path)
      }.value
    }
  }

  private func pan(_ translation: CGSize) -> CGSize {
    CGSize(width: dragged.width + translation.width, height: dragged.height + translation.height)
  }

  private func reset() {
    scale = 1
    settled = 1
    offset = .zero
    dragged = .zero
  }
}
