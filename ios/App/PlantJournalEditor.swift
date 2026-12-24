import SwiftUI

/// JournalEditor.showJournalEditor: `dialog_gradient_input` in a rounded bottom sheet, the
/// sheet of every journal action of the plant screen (Water, Note and "Add observation", the
/// More sheet's logs) and of editing an entry. The action's icon in a 52pt `bg_icon_circle`
/// beside its title in 20 medium, one outlined field of three lines or more, then Cancel and
/// Save at the end of the sheet. A note needs text; the other entries may be saved empty. The
/// text is trimmed and cut at Android's limit (JournalEntryText).
struct PlantJournalEditor: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let kind: PlantJournalKind
  /// Editing an entry (DetailJournalController.showEditJournalDialog) rather than adding one.
  let editing: Bool
  let save: (String) -> Bool
  @State private var text: String
  @State private var error: String?

  /// A new entry of `kind`: showNoteDialog, showWateringDialog or showLogDialog.
  init(log kind: PlantJournalKind, save: @escaping (String) -> Bool) {
    self.kind = kind
    self.editing = false
    self.save = save
    _text = State(initialValue: "")
  }

  /// "Edit entry" for an entry of the journal, its text in the field.
  init(edit entry: PlantJournalEntry, save: @escaping (String) -> Bool) {
    self.kind = entry.kind
    self.editing = true
    self.save = save
    _text = State(initialValue: entry.text ?? "")
  }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          HStack(spacing: Space.md) {
            IconBadge(icon: icon, size: 52, iconSize: 28)
            Text(title).appFont(size: TextSize.title, weight: .medium).foregroundStyle(ink)
              .frame(maxWidth: .infinity, alignment: .leading)
              .accessibilityAddTraits(.isHeader)
          }
          .padding(.vertical, Space.xs)
          OutlinedField(
            label: hint, text: $text, error: error, multiline: true, surface: sheetColour,
            identifier: "journalText")
        }
        .padding(.horizontal, Space.xl2).padding(.top, Space.xl2)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
      .scrollDismissesKeyboard(.interactively)
      HStack(spacing: Space.md) {
        Spacer(minLength: 0)
        Button(s.r("cancel")) { dismiss() }
          .appButton(.text)
          .accessibilityIdentifier("journalCancel")
        Button(s.r("save"), action: submit)
          .appButton(.filled)
          .accessibilityIdentifier("journalSave")
      }
      .padding(.horizontal, Space.xl2).padding(.vertical, Space.lg)
    }
    // The Material bottom sheet's own colour: the layout paints no background of its own.
    .background(sheetColour.ignoresSafeArea())
    .sheetMessages()
    .presentationDetents([.medium, .large])
    .onChange(of: text) { _, new in
      error = nil
      let cut = JournalEntryText.clipped(new)
      if cut != new { text = cut }
    }
  }

  private var sheetColour: Color { tone("surface_container_low") }

  /// Save: an empty note stays open with the error; anything else is saved and closes.
  private func submit() {
    guard let clean = JournalEntryText.saved(text, needsText: kind.needsText) else {
      error = s.r("journal_text_required")
      return
    }
    if save(clean) { dismiss() }
  }

  private var title: String {
    if editing { return s.r("edit_entry") }
    switch kind {
    case .note, .photo: return s.r("add_note")
    case .watering: return s.r("log_watering")
    case .fertilising: return s.r("log_fertilising")
    case .repotting: return s.r("log_repotting")
    case .pruning: return s.r("log_pruning")
    case .misting: return s.r("log_misting")
    }
  }

  private var hint: String {
    switch kind {
    case .note: return s.r("note_hint")
    case .photo: return s.r("photo_caption_hint")
    case .watering: return s.r("watering_hint")
    case .fertilising: return s.r("fertilising_hint")
    case .repotting: return s.r("repotting_hint")
    case .pruning: return s.r("pruning_hint")
    case .misting: return s.r("misting_hint")
    }
  }

  /// The sheet's icon (not the journal row's): the pencil for a note and for every edit, the
  /// watering can for watering and misting, the plant for the other logs (JournalAction).
  private var icon: String {
    if editing { return "ic_note_pencil" }
    switch kind {
    case .note: return "ic_note_pencil"
    case .photo: return "ic_gallery"
    case .watering, .misting: return "ic_watering"
    case .fertilising, .repotting, .pruning: return "ic_garden"
    }
  }
}
