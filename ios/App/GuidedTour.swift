import AVFoundation
import SwiftUI
import UIKit

/// A native counterpart to the Android v4 tour. All interaction is with bundled examples.
struct GuidedTour: View {
  @EnvironmentObject private var s: Store
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.scenePhase) private var phase
  @State private var flow = GuidedTourState()
  @StateObject private var music = GuidedTourMusic()
  @State private var flash = false
  @State private var scanning = false
  @State private var sweep: CGFloat = 0
  @State private var about = false
  @State private var topics = false
  @State private var conditions = false
  let finish: () -> Void

  private var still: Bool { reduceMotion || voiceOver }
  private var photo: String { flow.alternate ? "tour_canopy.webp" : "onboarding_intro_leaf.webp" }
  private var extra: String { flow.alternate ? "onboarding_intro_leaf.webp" : "tour_canopy.webp" }

  var body: some View {
    VStack(spacing: 0) {
      header
      HStack(spacing: Space.xs) {
        ForEach(0..<6) { index in
          Capsule().fill(index <= flow.page.progress ? leaf : soft).frame(height: 3)
        }
      }
      .padding(.horizontal, Space.gutter).padding(.bottom, Space.md)
      .accessibilityHidden(true)
      GeometryReader { geo in
        if flow.page == .camera {
          camera
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
              page(height: geo.size.height)
            }
            .padding(.horizontal, Space.gutter).padding(.bottom, Space.lg)
            .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
          }
          .id(flow.page)
          .transition(.opacity)
        }
      }
      if flow.page != .camera {
        Button(action: advance) {
          Text(actionTitle).appFont(.title).frame(maxWidth: .infinity, minHeight: 40)
        }
        .glassButton(prominent: true)
        .controlSize(.large)
        .padding(.horizontal, Space.gutter).padding(.vertical, Space.sm)
        .accessibilityIdentifier("introContinue")
      }
    }
    .foregroundStyle(ink)
    .pageBackground()
    .toolbar(.hidden, for: .navigationBar)
    .onAppear { music.resume() }
    .onDisappear { music.stop() }
    .onChange(of: phase) { _, value in
      if value == .active { music.resume() } else { music.pause() }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      notification in
      if let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
        let type = AVAudioSession.InterruptionType(rawValue: raw) {
        if type == .began { music.pause() }
        else if phase == .active,
          let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
          AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume) {
          music.resume()
        }
      }
    }
    .alert(s.r("tour_about"), isPresented: $about) {
      Button(s.r("close"), role: .cancel) {}
    } message: {
      Text(s.r("tour_info") + "\n\n" + s.r("tour_sources"))
    }
    .confirmationDialog(s.r("forum_spaces"), isPresented: $topics, titleVisibility: .visible) {
      Button(s.r("tour_general")) { flow.topic = .general }
      Button(s.r("tour_pests")) { flow.topic = .pests }
      Button(s.r("tour_fungus")) { flow.topic = .fungus }
      Button(s.r("cancel"), role: .cancel) {}
    }
    .confirmationDialog(s.r("forum_field_condition_title"), isPresented: $conditions, titleVisibility: .visible) {
      Button(s.r("forum_condition_unknown")) { flow.condition = nil }
      ForEach(ForumLabels.diagnosisKeys, id: \.self) { key in
        Button(s.forumCondition(key)) { flow.condition = key }
      }
      Button(s.r("cancel"), role: .cancel) {}
    }
  }

  private var header: some View {
    HStack(spacing: Space.xs) {
      Button {
        if flow.page == .welcome { about = true }
        else { change { flow.back() } }
      } label: {
        Icon(flow.page == .welcome ? "ic_info_outline" : "ic_back", size: 23)
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(flow.page == .welcome ? s.r("tour_about") : s.r("tour_back")))
      .accessibilityIdentifier("introBack")
      Text(title).appFont(.toolbar).lineLimit(1).minimumScaleFactor(0.7)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
      Button {
        music.toggle()
      } label: {
        Icon(music.muted ? "tour_sound_off" : "tour_sound_on", size: 22)
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(music.muted ? s.r("tour_sound_on") : s.r("tour_sound_off")))
      .accessibilityIdentifier("introAudio")
      Button {
        if flow.page == .thread { change { flow = GuidedTourState() } }
        else { complete() }
      } label: {
        Text(flow.page == .thread ? s.r("tour_start_over") : s.r("tour_skip"))
          .appFont(.bodyMedium).lineLimit(1).minimumScaleFactor(0.75)
          .frame(minHeight: 44)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("introSkip")
    }
    .padding(.horizontal, Space.sm)
    .disabled(scanning)
  }

  private var title: String {
    switch flow.page {
    case .welcome: return s.r("app_name")
    case .camera: return s.r("tour_photo")
    case .result: return s.r("tour_result")
    case .doctor, .advice: return s.r("tour_doctor")
    case .room, .garden: return s.r("garden_title")
    case .draft: return s.r("tour_compose")
    case .thread: return s.r("tour_forum")
    }
  }

  private var actionTitle: String {
    switch flow.page {
    case .welcome: return s.r("tour_start")
    case .camera: return s.r("tour_scan")
    case .result: return s.r("tour_ask")
    case .doctor: return s.r("tour_send")
    case .advice: return s.r("tour_add")
    case .room: return s.r("tour_save")
    case .garden: return s.r("tour_make")
    case .draft: return s.r("tour_show")
    case .thread: return s.r("tour_finish")
    }
  }

  private func change(_ update: () -> Void) {
    withAnimation(still ? nil : .easeInOut(duration: 0.54)) { update() }
  }

  private func advance() {
    if flow.page == .thread { complete() }
    else { change { _ = flow.next() } }
  }

  private func complete() {
    music.stop()
    finish()
  }

  @ViewBuilder private func page(height: CGFloat) -> some View {
    switch flow.page {
    case .welcome:
      art("tour_worry.webp", height: max(180, height - 160), animated: true)
      heading(s.r("tour_hello"), s.r("tour_story"))
    case .camera:
      EmptyView()
    case .result:
      art(photo, height: max(180, height - 175), badge: s.r("tour_example"))
      Text(s.r("tour_possible")).appFont(.bodyMedium).foregroundStyle(leaf)
      heading(s.r("tour_finding"), s.r("tour_detail"))
    case .doctor:
      art("tour_glass.webp", height: max(130, height - 245), badge: s.r("tour_context"))
      heading(s.r("tour_choose"), s.r("tour_advice"))
      choice(s.r("tour_question1"), selected: !flow.water, id: "introQuestion1") { flow.water = false }
      choice(s.r("tour_question2"), selected: flow.water, id: "introQuestion2") { flow.water = true }
    case .advice:
      art("tour_glass.webp", height: max(115, height - 260), badge: s.r("tour_sample_reply"))
      advice
    case .room:
      art("tour_window.webp", height: max(155, height - 210), animated: true)
      heading(s.r("tour_where"), s.r("tour_where_body"))
      HStack(spacing: Space.sm) {
        choice(s.r("tour_living"), selected: !flow.study, id: "introLiving") { flow.study = false }
        choice(s.r("tour_study"), selected: flow.study, id: "introStudy") { flow.study = true }
      }
    case .garden:
      art("tour_window.webp", height: max(125, height - 230), badge: s.r("tour_example"), animated: true)
      garden
    case .draft:
      draft
    case .thread:
      art("tour_relief.webp", height: max(130, height - 330), animated: true)
      thread
    }
  }

  private func art(_ name: String, height: CGFloat, badge: String? = nil, animated: Bool = false) -> some View {
    ZStack(alignment: .topLeading) {
      GuidedTourArtwork(name: name, animate: animated && !still && phase == .active)
      if let badge { PhotoChip(badge).padding(Space.md) }
    }
    .frame(height: height).frame(maxWidth: .infinity)
    .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
    .accessibilityHidden(true)
  }

  private func heading(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(title).appFont(.headline).accessibilityAddTraits(.isHeader)
      Text(detail).appFont(size: TextSize.titleSmall)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func choice(_ label: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack {
        Text(label).frame(maxWidth: .infinity, alignment: .leading)
        if selected { Icon("ic_check", size: 18) }
      }
    }
    .appButton(selected ? .tonal : .outlined, fullWidth: true)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier(id)
  }

  private var camera: some View {
    VStack(spacing: 0) {
      ZStack(alignment: .bottom) {
        GuidedTourArtwork(name: photo, animate: false)
          .accessibilityLabel(Text(s.r("tour_angle")))
        Color.white.opacity(flash ? 0.16 : 0).allowsHitTesting(false)
        VStack {
          HStack {
            PhotoChip(s.r("tour_example"))
            Spacer()
          }
          Spacer()
          if scanning {
            GeometryReader { geo in
              Rectangle().fill(leaf).frame(height: 3).offset(y: geo.size.height * sweep)
            }.frame(height: 160)
          }
          PhotoChip(s.r("tour_trigger"))
        }
        .padding(Space.lg)
      }
      .clipped()
      GlassGroup(spacing: Space.lg) {
        HStack {
          Button { flow.alternate.toggle() } label: {
            Icon("ic_gallery", size: 24).frame(width: 32, height: 32)
          }
          .glassButton().buttonBorderShape(.circle).controlSize(.large)
          .accessibilityLabel(Text(s.r("gallery")))
          .accessibilityIdentifier("introGallery")
          Spacer(minLength: Space.sm)
          Button {
            if still { advance() }
            else { scanning = true }
          } label: {
            Icon("ic_scan_shutter", size: 36).frame(width: 48, height: 48)
          }
          .glassButton(prominent: true).buttonBorderShape(.circle).controlSize(.large)
          .accessibilityLabel(Text(s.r("take_photo")))
          .accessibilityIdentifier("introCapture")
          Spacer(minLength: Space.sm)
          Button { flash.toggle() } label: {
            Icon(flash ? "ic_flash_on" : "ic_flash_off", size: 24).frame(width: 32, height: 32)
          }
          .glassButton().buttonBorderShape(.circle).controlSize(.large)
          .accessibilityLabel(Text(s.r("flash")))
          .accessibilityIdentifier("introFlash")
        }
        .padding(Space.lg)
        .disabled(scanning)
      }
      .background(tone("surface"))
      HStack(spacing: 0) {
        tab("ic_home", s.r("tab_home"))
        tab("ic_community", s.r("tab_community"))
        tab("ic_scan", s.r("tab_scan"), selected: true)
        tab("ic_garden", s.r("tab_garden"))
        tab("ic_profile", s.r("tab_profile"))
      }
      .padding(.vertical, Space.sm)
      .accessibilityHidden(true)
    }
    .task(id: scanning) {
      guard scanning else { return }
      sweep = 0
      withAnimation(.linear(duration: 0.70)) { sweep = 1 }
      try? await Task.sleep(nanoseconds: 700_000_000)
      guard !Task.isCancelled else { return }
      scanning = false
      advance()
    }
  }

  private func tab(_ icon: String, _ label: String, selected: Bool = false) -> some View {
    VStack(spacing: Space.xs) {
      Icon(icon, size: 23).padding(.horizontal, Space.md).padding(.vertical, Space.xs)
        .background(selected ? tone("primary_light") : .clear, in: Capsule())
      Text(label).appFont(.captionRegular).lineLimit(1)
    }
    .foregroundStyle(selected ? leaf : ink)
    .frame(maxWidth: .infinity)
  }

  private var advice: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.md) {
        ButtonLabel(s.r("tour_context"), icon: "ic_doctor_chat").appFont(.title)
        HStack {
          Spacer(minLength: Space.lg)
          Text(flow.water ? s.r("tour_question2") : s.r("tour_question1")).appFont(.body)
            .padding(Space.md).background(tone("primary_light"), in: RoundedRectangle(cornerRadius: Radius.md))
        }
        Text(flow.water ? s.r("tour_answer2") : s.r("tour_answer1")).appFont(.body)
          .padding(Space.md).background(soft, in: RoundedRectangle(cornerRadius: Radius.md))
      }
      .card()
      Text(s.r("tour_note")).appFont(.body)
    }
  }

  private var garden: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      heading(s.r("tour_saved"), flow.gardenOpen ? s.r("tour_saved_scan") : s.r("tour_saved_body"))
      Button { flow.gardenOpen.toggle() } label: {
        VStack(alignment: .leading, spacing: Space.sm) {
          if flow.gardenOpen {
            HStack(spacing: Space.md) {
              thumb(photo, side: 65)
              VStack(alignment: .leading) {
                Text(s.r("tour_nickname")).appFont(.title)
                Text(s.r("tour_today")).appFont(.body)
              }
              Spacer(minLength: 0)
            }
          } else {
            HStack {
              Icon("ic_garden", size: 24).foregroundStyle(leaf)
              VStack(alignment: .leading) {
                Text(flow.study ? s.r("tour_study") : s.r("tour_living")).appFont(.title)
                Text(s.r("tour_plants")).appFont(.body)
              }
              Spacer()
              Image(systemName: "chevron.right")
            }
            HStack(spacing: Space.sm) {
              thumb("tour_tree.webp", side: 54)
              thumb("tour_neighbor04.webp", side: 54)
              thumb("tour_neighbor03.webp", side: 54)
            }
          }
        }
        .card()
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("introRoomCard")
    }
  }

  private var topicLabel: String {
    switch flow.topic {
    case .general: return s.r("tour_general")
    case .pests: return s.r("tour_pests")
    case .fungus: return s.r("tour_fungus")
    }
  }

  private var conditionLabel: String {
    flow.condition.map { s.forumCondition($0) } ?? s.r("forum_condition_unknown")
  }

  private var postTitle: String { flow.tip ? s.r("tour_tip_title") : s.r("tour_post") }
  private var postBody: String {
    if flow.tip { return s.r("tour_tip_body") }
    return flow.topic == .pests ? s.r("tour_post2") : s.r("tour_post1")
  }

  private var draft: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text(s.r("tour_local")).appFont(.body)
      HStack(spacing: Space.sm) {
        choice(s.r("forum_kind_question"), selected: !flow.tip, id: "introKindQuestion") { flow.tip = false }
        choice(s.r("forum_kind_tip"), selected: flow.tip, id: "introKindTip") { flow.tip = true }
      }
      sampleField(s.r("forum_field_title"), value: postTitle)
      sampleField(s.r("forum_field_body"), value: postBody)
      Text(s.r("forum_field_photos")).appFont(.body)
      HStack(spacing: Space.sm) {
        thumb(photo, side: 76)
        Button { flow.extraPhoto.toggle() } label: {
          if flow.extraPhoto { thumb(extra, side: 76) }
          else {
            Image(systemName: "plus").foregroundStyle(leaf)
              .frame(width: 76, height: 76)
              .background(soft, in: RoundedRectangle(cornerRadius: Radius.md))
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(s.r("tour_sample_photo")))
        .accessibilityIdentifier("introExtraPhoto")
      }
      picker("ic_leaf", s.r("forum_field_space", topicLabel), id: "introTopic") { topics = true }
      picker("ic_first_aid", s.r("forum_field_condition", conditionLabel), id: "introCondition") { conditions = true }
      sampleField(s.r("forum_field_species"), value: s.r("tour_dracaena"))
    }
  }

  private func sampleField(_ label: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(label).appFont(.captionRegular)
      Text(value).appFont(size: TextSize.titleSmall)
    }
    .padding(Space.md).frame(maxWidth: .infinity, alignment: .leading)
    .overlay(RoundedRectangle(cornerRadius: Radius.chip).strokeBorder(tone("card_stroke"), lineWidth: 1))
    .accessibilityElement(children: .combine)
  }

  private func picker(_ icon: String, _ title: String, id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack {
        Icon(icon, size: 22).foregroundStyle(leaf)
        Text(title).appFont(.title)
        Spacer()
        Image(systemName: "chevron.right").foregroundStyle(leaf)
      }
      .card()
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(id)
  }

  private var reply: String {
    if flow.tip { return flow.secondReply ? s.r("tour_tip_next") : s.r("tour_tip_first") }
    if flow.secondReply { return flow.topic == .pests ? s.r("tour_other2") : s.r("tour_other1") }
    return flow.topic == .pests ? s.r("tour_response2") : s.r("tour_response1")
  }

  private var thread: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      heading(s.r("tour_response"), s.r("tour_respond"))
      HStack(alignment: .center, spacing: Space.md) {
        thumb(photo, side: 60)
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(flow.condition == nil ? topicLabel : topicLabel + ", " + conditionLabel)
            .appFont(.bodySmall)
          Text(postTitle).appFont(.title)
        }
        Spacer(minLength: 0)
      }
      .card()
      HStack(alignment: .top, spacing: Space.sm) {
        let author = flow.secondReply ? s.r("tour_second") : s.r("tour_name")
        Text(String(author.prefix(1))).appFont(.title)
          .frame(width: 32, height: 32).foregroundStyle(tone("on_primary"))
          .background(leaf, in: Circle()).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(author).appFont(.title)
          Text(s.r("tour_sample_reply")).appFont(.captionRegular)
          Text(reply).appFont(.body)
        }
      }
      Button { flow.secondReply.toggle() } label: {
        Text(s.r("tour_more"))
      }
      .appButton(.text)
      .accessibilityIdentifier("introMore")
    }
  }

  private func thumb(_ name: String, side: CGFloat) -> some View {
    GuidedTourArtwork(name: name, animate: false)
      .frame(width: side, height: side)
      .clipShape(RoundedRectangle(cornerRadius: Radius.small)).accessibilityHidden(true)
  }
}

/// The same score, transcoded for AVAudioPlayer. Never interrupt existing media playback.
private final class GuidedTourMusic: ObservableObject {
  @Published private(set) var muted = AVAudioSession.sharedInstance().isOtherAudioPlaying
  private var player: AVAudioPlayer?

  func resume(explicit: Bool = false) {
    guard !muted else { return }
    if player == nil {
      let session = AVAudioSession.sharedInstance()
      guard explicit || !session.isOtherAudioPlaying else { muted = true; return }
      guard let url = Bundle.main.url(forResource: "tour_morning", withExtension: "m4a") else { return }
      do {
        try session.setCategory(.ambient, mode: .default)
        let sound = try AVAudioPlayer(contentsOf: url)
        sound.numberOfLoops = -1
        sound.prepareToPlay()
        player = sound
      } catch {
        muted = true
        return
      }
    }
    player?.play()
  }

  func toggle() {
    muted.toggle()
    if muted { pause() } else { resume(explicit: true) }
  }

  func pause() { player?.pause() }

  func stop() {
    player?.stop()
    player = nil
  }
}
