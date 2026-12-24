import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The daily allowances the server meters (the app only shows them).
enum MeteredFeature: Equatable {
  case analysis, frontier, identify, chat, carePlan, liveScan, other
}

/// What the app says when a metered feature is refused. The title names the allowance that
/// ran out, the body says what the plan can do about it, as in the Android limit dialog.
struct MeteredRefusal: Equatable {
  enum Offer: Equatable {
    /// A guest signs in for a bigger allowance.
    case signIn
    /// A member below Pro sees the plans.
    case plans
    case none
  }
  let title: ScanText
  let body: ScanText
  let offer: Offer

  /// Nil unless the error is a used-up daily allowance (429) or a plan requirement (402). A
  /// plain rate limit, which the server also answers with 429, arrives as
  /// `.server(429, "rate_limited")` and is a "wait a moment" problem, not a limit dialog.
  /// `plansOffered` is Android's `ProUi.ENABLED`: off, the text names no plan and a member
  /// gets no plans button.
  static func make(
    _ error: Error, feature: MeteredFeature, member: Bool, plan: String,
    plansOffered: Bool = true
  ) -> MeteredRefusal? {
    let pro = plan.lowercased() == "pro"
    let offer: Offer = member ? (pro || !plansOffered ? .none : .plans) : .signIn
    switch error {
    case APIError.quota:
      let body =
        plansOffered ? quotaBody(plan: plan, guest: !member) : neutralQuotaBody(guest: !member)
      return MeteredRefusal(title: title(feature), body: body, offer: offer)
    case APIError.server(402, _) where !plansOffered:
      // Android's plan-neutral refusal (metered_unavailable_*).
      return MeteredRefusal(
        title: feature == .frontier
          ? ScanText("Frontier needs an account", "Для Frontier нужен аккаунт")
          : ScanText("Cloud feature unavailable right now", "Облачная функция сейчас недоступна"),
        body: ScanText(
          "Sign in to a PlantDiseases account to get a daily allowance for this option.",
          "Войдите в аккаунт PlantDiseases, чтобы получить дневной лимит для этой функции."),
        offer: member ? .none : .signIn)
    case APIError.server(402, _):
      let title =
        pro
        ? ScanText("Cloud feature unavailable right now", "Облачная функция сейчас недоступна")
        : ScanText("This cloud feature needs PRO", "Для этой облачной функции нужен PRO")
      let body =
        pro
        ? ScanText(
          "PRO is already active, so no further upgrade is needed. Try again later.",
          "PRO уже активен, дополнительное повышение тарифа не требуется. Попробуйте позже.")
        : ScanText(
          "Pro includes this feature. You can keep using the free tools.",
          "Эта функция входит в Pro. Бесплатные инструменты остаются доступны.")
      return MeteredRefusal(title: title, body: body, offer: offer)
    default:
      return nil
    }
  }

  static func title(_ feature: MeteredFeature) -> ScanText {
    switch feature {
    case .analysis: return ScanText("Gamma scans used up for today", "Сканы Gamma на сегодня закончились")
    case .frontier:
      return ScanText("Frontier scans used up for today", "Сканы Frontier на сегодня закончились")
    case .identify:
      return ScanText(
        "Plant identifications used up for today", "Определения растений на сегодня закончились")
    case .chat:
      return ScanText(
        "AI Plant Doctor questions used up for today", "Вопросы ИИ-врачу на сегодня закончились")
    case .carePlan:
      return ScanText(
        "New care plans used up for today", "Новые планы ухода на сегодня закончились")
    case .liveScan:
      return ScanText("Live scans used up for today", "Живые сканы на сегодня закончились")
    case .other: return ScanText("Daily limit reached", "Дневной лимит исчерпан")
    }
  }

  static func quotaBody(plan: String, guest: Bool) -> ScanText {
    let main: ScanText
    switch plan.lowercased() {
    case "pro":
      main = ScanText(
        "You have used today's PRO fair-use allowance. Try again after the daily reset.",
        "Лимит добросовестного использования PRO на сегодня исчерпан. Попробуйте после обновления дневного лимита.")
    case "plus":
      main = ScanText(
        "You have used today's Plus allowance. Try again after the daily reset or upgrade to Pro for higher limits.",
        "Лимит Plus на сегодня исчерпан. Попробуйте после обновления дневного лимита или перейдите на Pro с повышенными лимитами.")
    default:
      main = ScanText(
        "You have used today's free cloud allowance. Try again after the daily reset or see Plus and Pro for higher limits.",
        "Бесплатный лимит на сегодня исчерпан. Попробуйте после обновления дневного лимита или посмотрите Plus и Pro с повышенными лимитами.")
    }
    guard guest else { return main }
    return ScanText(
      main.en + " Signed-in accounts get a bigger daily allowance.",
      main.ru + " После входа в аккаунт дневной лимит больше.")
  }

  /// The used-up allowance while plans are hidden: when it comes back, and for a guest that
  /// signing in gives more.
  static func neutralQuotaBody(guest: Bool) -> ScanText {
    let main = ScanText(
      "You have used today's allowance. Try again after the daily reset.",
      "Лимит на сегодня исчерпан. Попробуйте после обновления дневного лимита.")
    guard guest else { return main }
    return ScanText(
      main.en + " Signed-in accounts get a bigger daily allowance.",
      main.ru + " После входа в аккаунт дневной лимит больше.")
  }

  static let signInButton = ScanText("Sign in", "Войти")
  static let plansButton = ScanText("See plans", "Посмотреть тарифы")
}

/// A failed request, ready to show: a title, one line of detail and what can be done.
struct ScanProblem: Equatable {
  let title: ScanText
  let detail: ScanText
  /// Trying the same thing again can help.
  let retryable: Bool
  /// Set for a refused allowance: the screen adds the sign-in or plans button.
  let refusal: MeteredRefusal?

  static func make(
    _ error: Error, feature: MeteredFeature = .analysis, member: Bool = false, plan: String = "free",
    plansOffered: Bool = true
  ) -> ScanProblem {
    if let refusal = MeteredRefusal.make(
      error, feature: feature, member: member, plan: plan, plansOffered: plansOffered)
    {
      return ScanProblem(
        title: refusal.title, detail: refusal.body, retryable: false, refusal: refusal)
    }
    if let url = error as? URLError {
      switch url.code {
      case .timedOut, .cannotConnectToHost:
        return plain(
          "Server Not Responding", "Сервер не отвечает",
          "The server did not respond in time. Please try again later.",
          "Сервер не ответил вовремя. Попробуйте позже.")
      default:
        return plain(
          "No Internet Connection", "Нет интернета",
          "Check your network connection and try again.",
          "Проверьте подключение к сети и повторите попытку.")
      }
    }
    switch error {
    case APIError.server(503, _):
      return plain(
        "Server is warming up", "Сервер запускается",
        "The model is still loading on the server. Wait a few seconds and try again.",
        "Модель ещё загружается на сервере. Подождите несколько секунд и повторите.")
    case APIError.server(let status, _) where status == 400 || status == 413 || status == 415:
      return plain(
        "Unsupported image", "Формат не поддерживается",
        "Please use a JPEG, PNG, WebP or BMP photo and try again.",
        "Используйте фото в формате JPEG, PNG, WebP или BMP и попробуйте снова.", retry: false)
    case APIError.server(403, _), APIError.server(429, _):
      return plain(
        "Server Busy", "Сервер занят",
        "Too many requests. Please wait a moment and try again.",
        "Слишком много запросов. Подождите немного и повторите.")
    case APIError.unavailable:
      return plain(
        "Model unavailable", "Модель недоступна",
        "This model is not available right now. Try again later.",
        "Эта модель сейчас недоступна. Повторите попытку позже.")
    case APIError.invalid, is DecodingError:
      return plain(
        "Couldn't trust this result", "Результат нельзя принять",
        "The diagnosis came back incomplete or inconsistent. Retake a sharp, well-lit photo of a single leaf.",
        "Диагноз пришёл неполным или противоречивым. Сделайте резкое фото одного листа при хорошем освещении.",
        retry: false)
    case APIError.signInRequired:
      return plain(
        "Sign in to continue", "Войдите, чтобы продолжить",
        "This action needs an account.", "Для этого действия нужен аккаунт.", retry: false)
    default:
      return plain(
        "Analysis Failed", "Ошибка анализа",
        "Something went wrong. Please try again.", "Что-то пошло не так. Повторите попытку.")
    }
  }

  private static func plain(
    _ titleEn: String, _ titleRu: String, _ detailEn: String, _ detailRu: String,
    retry: Bool = true
  ) -> ScanProblem {
    ScanProblem(
      title: ScanText(titleEn, titleRu), detail: ScanText(detailEn, detailRu), retryable: retry,
      refusal: nil)
  }
}
