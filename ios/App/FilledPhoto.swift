import SwiftUI

extension Image {
  /// The parent owns the slot. A wide or tall image can draw beyond it to fill it,
  /// but cannot enlarge the row, change its hit area or move its neighbours.
  func filledPhoto() -> some View {
    Color.clear
      .overlay { self.resizable().scaledToFill() }
      .clipped()
      .contentShape(Rectangle())
  }
}
