import SwiftUI

/// The before and after screen (PhotoCompareActivity): both photos fitted on black, the
/// "after" photo shown right of a white divider that follows the finger, a scrim bar at the
/// top with the back button and the title, and the legend at the bottom.
struct PhotoCompareView: View {
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject var s: Store
  let before: URL
  let after: URL
  @State private var left: UIImage?
  @State private var right: UIImage?
  @State private var fraction: CGFloat = 0.5

  var body: some View {
    VStack(spacing: 0) {
      topBar
      GeometryReader { geo in
        let width = geo.size.width
        let x = fraction * width
        ZStack {
          if let left { Image(uiImage: left).resizable().scaledToFit() }
          if let right {
            Image(uiImage: right).resizable().scaledToFit()
              .frame(width: width, height: geo.size.height)
              .mask(alignment: .leading) {
                Rectangle().frame(width: max(0, width - x)).offset(x: x)
              }
          }
          Rectangle().fill(Color.white).frame(width: 3).position(x: x, y: geo.size.height / 2)
            .frame(width: width, height: geo.size.height)
          Circle().fill(Color.white).frame(width: 28, height: 28)
            .position(x: x, y: geo.size.height / 2)
        }
        .frame(width: width, height: geo.size.height)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { drag in
            fraction = min(1, max(0, drag.location.x / max(width, 1)))
          })
        .accessibilityElement()
        .accessibilityLabel(Text(s.r("photo_compare_title")))
        .accessibilityValue(Text("\(Int((fraction * 100).rounded()))%"))
        .accessibilityAdjustableAction { direction in
          switch direction {
          case .increment: fraction = min(1, fraction + 0.1)
          case .decrement: fraction = max(0, fraction - 0.1)
          @unknown default: break
          }
        }
      }
      legend
    }
    .background(Color.black.ignoresSafeArea())
    .preferredColorScheme(.dark)
    .task {
      let urls = (before, after)
      let loaded = await Task.detached(priority: .userInitiated) {
        (UIImage(contentsOfFile: urls.0.path), UIImage(contentsOfFile: urls.1.path))
      }.value
      left = loaded.0
      right = loaded.1
    }
  }

  private var topBar: some View {
    HStack(spacing: Space.lg) {
      Button {
        dismiss()
      } label: {
        Icon("ic_back", size: 28).foregroundStyle(Color.white).frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(s.r("close")))
      .accessibilityIdentifier("compareClose")
      Text(s.r("photo_compare_title")).appFont(.body).foregroundStyle(Color.white)
        .frame(maxWidth: .infinity)
        .accessibilityAddTraits(.isHeader)
      Color.clear.frame(width: 44, height: 44)
    }
    .padding(.horizontal, Space.lg).padding(.vertical, Space.xs)
    .background(tone("camera_control_scrim").ignoresSafeArea(edges: .top))
  }

  private var legend: some View {
    HStack {
      Text(s.r("photo_compare_left")).appFont(.bodySmall).foregroundStyle(Color.white)
      Spacer()
      Text(s.r("photo_compare_right")).appFont(.bodySmall).foregroundStyle(Color.white)
    }
    .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
    .background(tone("camera_control_scrim").ignoresSafeArea(edges: .bottom))
  }
}
