import SwiftUI
import UserNotifications

@MainActor
final class Store: ObservableObject {
  @Published var garden = Garden()
  @Published var tab = 0
  @Published var message: String?
  @Published var messageHosts = [UUID]()
  @Published var selected: Scan?
  /// The plant whose page asked for a new scan: the next accepted result joins it.
  var scanTarget: UUID?
  /// A result was saved since the Profile tab was last opened (Android's new-result badge
  /// on Profile, where My scans lives).
  @Published var newResult = false
  @Published var busy = false
  @Published var frontier = false
  /// The server's last word on whether the live scan is open to everyone, kept so the entry
  /// does not blink in at launch.
  @Published private(set) var liveOpen = false
  /// Goes up when the live scans of a plant may have changed.
  @Published var liveChanges = 0
  let aqua = AquaDownload(installed: Aqua.installed, version: Aqua.version)
  @Published var russian =
    UserDefaults.standard.object(forKey: "ru") as? Bool
    ?? (Locale.preferredLanguages.first?.hasPrefix("ru") == true)
  {
    didSet { if !demo { UserDefaults.standard.set(russian, forKey: "ru") } }
  }
  let root: URL
  lazy var leafArchive = LeafArchive(root: demo ? root.appendingPathComponent(UUID().uuidString) : root)
  let demo: Bool
  /// A UI test asked for the first-launch pages, which demo mode otherwise skips.
  let demoIntro: Bool
  private var readable = true
  private static let liveKey = "liveScanOpen"
  var locale: String { russian ? "ru" : "en" }
  func t(_ en: String, _ ru: String) -> String { russian ? ru : en }
  var manifest: URL { root.appendingPathComponent("garden.json") }

  init() {
    #if DEBUG
      demo = ProcessInfo.processInfo.arguments.contains("-UITest")
      demoIntro = demo && ProcessInfo.processInfo.arguments.contains("-FirstLaunch")
    #else
      demo = false
      demoIntro = false
    #endif
    root = URL.applicationSupportDirectory.appendingPathComponent(demo ? "simulation" : "garden")
    liveOpen = !demo && UserDefaults.standard.bool(forKey: Self.liveKey)
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      if demo { russian = false }
      if !demo && FileManager.default.fileExists(atPath: manifest.path) {
        garden = try JSONDecoder().decode(Garden.self, from: Data(contentsOf: manifest))
      }
    } catch {
      readable = false
      message = t(
        "Could not open the garden. The saved file is unchanged.",
        "Не удалось открыть сад. Файл сохранён без изменений.")
    }
  }

  @discardableResult func update(_ change: (inout Garden) -> Void) -> Bool {
    guard readable else {
      message = t("Garden unavailable", "Сад недоступен")
      return false
    }
    var copy = garden
    change(&copy)
    do {
      try JSONEncoder().encode(copy).write(
        to: manifest, options: [.atomic, .completeFileProtection])
      garden = copy
      return true
    } catch {
      message = t("Unable to save changes", "Не удалось сохранить изменения")
      return false
    }
  }

  func photo(_ scan: Scan) -> URL { root.appendingPathComponent(scan.filename) }
  func image(_ scan: Scan) -> UIImage? { UIImage(contentsOfFile: photo(scan).path) }

  func save(_ result: Diagnosis, jpeg: Data) throws {
    var scan = Scan(result: result)
    // A scan started from a plant page joins that plant, as Android's does.
    if let target = scanTarget, result.canAssign, garden.plant(target) != nil {
      scan.plantID = target
    }
    try jpeg.write(to: photo(scan), options: [.atomic, .completeFileProtection])
    guard update({ $0.scans.insert(scan, at: 0) }) else {
      try? FileManager.default.removeItem(at: photo(scan))
      // Stop runScan before it can mistake the previous selection for a new scan.
      throw GardenSaveFailure()
    }
    if scan.plantID != nil { scanTarget = nil }
    selected = scan
    newResult = true
  }

  struct GardenSaveFailure: Error {}

  func report(_ error: Error) {
    if error is GardenSaveFailure { return } // update already supplied the reason.
    // A used-up daily allowance has its own dialog (Android's MeteredAccessUi).
    if showLimit(error) { return }
    switch error {
    case APIError.quota:
      message = t("Request limit reached. Try later.", "Лимит запросов исчерпан. Попробуйте позже.")
    case APIError.unavailable:
      message = t(
        "Model unavailable. Check your connection or download Aqua in Profile.",
        "Модель недоступна. Проверьте подключение или скачайте Aqua в профиле.")
    case APIError.signInRequired:
      message = t("Sign in to continue.", "Войдите, чтобы продолжить.")
    case APIError.invalid, is DecodingError:
      message = t(
        "Unreadable result. No diagnosis was saved.",
        "Не удалось прочитать результат. Диагноз не сохранён.")
    default:
      message = t(
        "Could not complete this request. Please try again.",
        "Не удалось выполнить запрос. Повторите попытку.")
    }
  }

  func downloadAqua(automatic: Bool) {
    guard !demo else { return }
    // Keep the transfer alive when the user switches tabs or opens another screen.
    Task {
      do {
        try await aqua.install(automatic: automatic, using: Aqua.sync)
      } catch {
        if !automatic { report(error) }
      }
    }
  }

  func refresh() async {
    if !demo, let caps: Capabilities = try? await API.fetch(API.request("capabilities")) {
      frontier = caps.frontier
      setLiveOpen(caps.liveScanOpen)
    }
  }

  func setLiveOpen(_ open: Bool) {
    guard !demo else { return }
    if liveOpen != open { liveOpen = open }
    UserDefaults.standard.set(open, forKey: Self.liveKey)
  }
}

@main
struct PlantApp: App {
  @StateObject private var s = Store()
  @StateObject private var session = Session()
  /// The first-launch pages were finished (Android's `onboarding_done`).
  @AppStorage("introSeen") private var introSeen = false
  @AppStorage("iphoneOnlineServicesExplained") private var servicesExplained = false
  /// Demo mode keeps nothing between launches: its first-launch pages end here.
  @State private var demoIntroDone = false
  var body: some Scene {
    WindowGroup {
      Group {
        if s.demo ? s.demoIntro && !demoIntroDone : (!introSeen || !servicesExplained) {
          Onboarding {
            if s.demo {
              demoIntroDone = true
              return
            }
            // A new install is offered an account next, as Android opens its account
            // screen after onboarding.
            if !introSeen { UserDefaults.standard.set(true, forKey: RootTabs.offerAccountKey) }
            servicesExplained = true
            introSeen = true
          }
        } else {
          RootTabs()
        }
      }
      .environmentObject(s)
      .environmentObject(session)
      .environment(\.locale, Locale(identifier: s.locale))
      .tint(leaf)
      .inkSectionTitles()
      .alert(
        s.r("app_name"),
        isPresented: Binding(
          get: { s.messageHosts.isEmpty && s.message != nil },
          set: { if !$0 && s.messageHosts.isEmpty { s.message = nil } })
      ) {
        Button("OK") { s.message = nil }
      } message: {
        Text(s.message ?? "")
      }
    }
  }
}

/// The five tabs in Android's order (`bottom_nav_menu.xml`): Home, Community, Scan in the
/// middle, Garden, Profile, with Android's labels and icons. The tab bar is the system's
/// Liquid Glass bar. Home carries the count of unread notifications (Android puts a dot
/// there and the number on Home's bell); Profile shows 1 after a new result, until opened.
struct RootTabs: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @ObservedObject private var activity = CommunityActivity.shared
  @ObservedObject private var network = ScannerConnectivity.shared
  @ObservedObject private var notifications = NotificationsCenter.shared
  @Environment(\.scenePhase) private var phase
  static let offerAccountKey = "offerAccountAfterIntro"

  var body: some View {
    TabView(selection: $s.tab) {
      Tab(s.r("tab_home"), image: "ic_home", value: 0) {
        NavigationStack { Home() }
      }
      .badge(notifications.unread)
      Tab(s.r("tab_community"), image: "ic_community", value: 1) {
        NavigationStack { Community() }
      }
      Tab(s.r("tab_scan"), image: "ic_scan", value: 2) {
        NavigationStack { ScannerView() }
      }
      Tab(s.r("tab_garden"), image: "ic_garden", value: 3) {
        NavigationStack { GardenView() }
      }
      Tab(s.r("tab_profile"), image: "ic_profile", value: 4) {
        NavigationStack { Profile() }
      }
      .badge(s.newResult ? 1 : 0)
    }
    .tabBarShrinksOnScroll()
    .onChange(of: phase == .active && network.online, initial: true) { _, ready in
      guard ready else { return }
      s.downloadAqua(automatic: true)
      Task { await s.refresh() }
    }
    .onChange(of: phase == .active && network.online ? session.member?.actorID : nil, initial: true) { _, member in
      if !s.demo, member != nil { session.sendLeafReports(s.leafArchive) }
    }
    .task { await offerAccount() }
    // New answers for the member: asked at launch, after sign-in or sign-out and each time
    // the app comes back to the front. There is no push on iPhone.
    .task(id: session.signedIn) { await refreshActivity() }
    .onChange(of: phase) { _, now in
      guard now == .active else { return }
      ShareMembership.shared.refresh()
      Task { await refreshActivity() }
    }
    .onChange(of: s.tab) { _, tab in
      if tab == 4 { s.newResult = false }
      // Leaving the scanner drops a plant page's request for a scan.
      if tab != 2 { s.scanTarget = nil }
    }
    .sheet(item: $s.selected) { scan in
      NavigationStack { ResultView(scan: scan) }.signInGate().sheetMessages()
    }
    .signInGate()
  }

  /// The Community's unread answers and the notification centre's rows (due care reminders,
  /// answers, moderators' decisions), which Home's bell and tab badge count.
  private func refreshActivity() async {
    await activity.refresh(signedIn: session.signedIn)
    await notifications.sync(s, signedIn: session.signedIn)
  }

  /// Right after the first-launch pages, once: the sign-in sheet, which the person can
  /// close to stay a guest.
  private func offerAccount() async {
    guard !s.demo, UserDefaults.standard.bool(forKey: RootTabs.offerAccountKey) else { return }
    UserDefaults.standard.set(false, forKey: RootTabs.offerAccountKey)
    _ = await session.requireAccount(.general)
  }
}

extension Store {
  func scheduleWatering(_ id: UUID) {
    guard !demo else { return }
    let center = UNUserNotificationCenter.current()
    let key = "watering." + id.uuidString
    center.removePendingNotificationRequests(withIdentifiers: [key])
    guard garden.plants.first(where: { $0.id == id })?.wateringReminder == true else { return }
    Task {
      do {
        let allowed = try await center.requestAuthorization(options: [.alert, .sound])
        guard let plant = garden.plants.first(where: { $0.id == id }),
          let date = plant.reminderDate()
        else { return }
        guard allowed else { throw APIError.unavailable }
        let content = UNMutableNotificationContent()
        // Android's PlantReminderWorker: "Time to water Ficus!" under the reminder's name.
        content.title = r("reminder_notif_watering", plant.name)
        content.body = r("reminder_watering")
        content.sound = .default
        let parts = Calendar.current.dateComponents(
          [.year, .month, .day, .hour, .minute, .second], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        try await center.add(
          UNNotificationRequest(identifier: key, content: content, trigger: trigger))
      } catch {
        update { g in
          if let i = g.plants.firstIndex(where: { $0.id == id }) {
            g.plants[i].wateringReminder = false
          }
        }
        message = r("reminder_notifications_permission")
      }
    }
  }
}
