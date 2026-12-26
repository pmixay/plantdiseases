import Foundation

/// The icon of a room (Android RoomPresets.iconFor): the preset whose label, in the language
/// on screen, or whose key is the room's name, compared as room names are (without case or
/// surrounding space); `ic_room` for any other name and for the unassigned bucket. A room
/// here is only a name, so the stored preset key Android checks first is the name itself.
enum RoomIcons {
  /// Android's presets in its order: the key, the string of the label and the drawable.
  static let presets: [(key: String, label: String, icon: String)] = [
    ("living", "room_preset_living", "ic_room_living"),
    ("bedroom", "room_preset_bedroom", "ic_room_bedroom"),
    ("kitchen", "room_preset_kitchen", "ic_room_kitchen"),
    ("office", "room_preset_office", "ic_room_office"),
    ("balcony", "room_preset_balcony", "ic_light"),
    ("bathroom", "room_preset_bathroom", "ic_humidity"),
    ("other", "room_preset_other", "ic_room"),
  ]

  /// The generic room glyph.
  static let fallback = "ic_room"

  /// `text` gives a string by its Android name in the language on screen. Nil is the
  /// unassigned bucket.
  static func icon(forRoom name: String?, text: (String) -> String) -> String {
    let key = GardenRooms.key(name ?? "")
    guard !key.isEmpty else { return fallback }
    let preset = presets.first { preset in
      GardenRooms.key(text(preset.label)) == key || GardenRooms.key(preset.key) == key
    }
    return preset?.icon ?? fallback
  }
}
