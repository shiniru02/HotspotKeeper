import Foundation
import NetworkExtension
import Network
import SwiftUI

// ID общего репозитория HotspotKeeper: не меняется при переименовании.
// Релизы для iPad в нём — с тегами ipad-v…
let kRepoID = 1484438982

// MARK: - Настройки

enum S {
    static let d = UserDefaults.standard
    static func registerDefaults() {
        d.register(defaults: [
            "targetDevice": "",
            "wakeTimeout": 25,
            "wakeAttempts": 3,
            "pauseMinutes": 60,
            "graceWifi": 5,
        ])
    }
    static var targetDevice: String { (d.string(forKey: "targetDevice") ?? "").trimmingCharacters(in: .whitespaces) }
    static var wakeTimeout: Int { min(60, max(5, d.integer(forKey: "wakeTimeout"))) }
    static var wakeAttempts: Int { min(5, max(1, d.integer(forKey: "wakeAttempts"))) }
    /// Сколько ждать, пока iPad сам сядет на знакомую Wi‑Fi (только автозапуск), с.
    static var graceWifi: Int { min(30, max(0, d.integer(forKey: "graceWifi"))) }
    /// Пауза автозапуска после «Отмена»/«Не сейчас», мин. 0 — до ручного подключения.
    static var pauseMinutes: Int { max(0, d.integer(forKey: "pauseMinutes")) }
    static var pausedUntil: Date? {
        get { d.object(forKey: "pausedUntil") as? Date }
        set { d.set(newValue, forKey: "pausedUntil") }
    }
    static var isPaused: Bool { (pausedUntil ?? .distantPast) > Date() }
    static var pauseText: String {
        guard let u = pausedUntil, u > Date() else { return "" }
        if u == .distantFuture { return "до ручного подключения" }
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return "до \(f.string(from: u))"
    }

    /// Имя сети хотспота: из последнего пробуждения, иначе имя iPhone (обычно совпадает).
    static var hotspotSSID: String {
        let s = d.string(forKey: "hotspotSSID") ?? ""
        return s.isEmpty ? targetDevice : s
    }
}

// MARK: - Страж

enum KeeperState: Equatable {
    case idle
    case paused(String)
    case working(String)
    case ok(String)
    case failed(String)

    var title: String {
        switch self {
        case .idle: return "Ожидание"
        case .paused: return "Пауза"
        case .working: return "Переподключаюсь…"
        case .ok: return "Подключено"
        case .failed: return "Не удалось"
        }
    }
    var detail: String {
        switch self {
        case .idle: return "Нажми «Подключиться сейчас» или настрой автозапуск из Команд."
        case .working(let s), .ok(let s), .failed(let s), .paused(let s): return s
        }
    }
    var color: Color {
        switch self {
        case .idle, .paused: return .secondary
        case .working: return .orange
        case .ok: return .green
        case .failed: return .red
        }
    }
    var symbol: String {
        switch self {
        case .idle: return "personalhotspot"
        case .paused: return "pause.circle.fill"
        case .working: return "arrow.triangle.2.circlepath"
        case .ok: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }
}

@MainActor
final class Keeper: ObservableObject {
    static let shared = Keeper()

    @Published private(set) var state: KeeperState =
        S.isPaused ? .paused("Автозапуск \(S.pauseText).") : .idle
    /// Идёт автоматический запуск — можно нажать «Не сейчас».
    @Published private(set) var autoRun = false
    private var skipRequested = false
    @Published private(set) var logLines: [String] = UserDefaults.standard.stringArray(forKey: "log") ?? []
    private var busy = false
    private var runID = 0

    init() {
        // Прошлый запуск не дошёл до конца — его остановила iOS (фон, сон, нехватка времени).
        if let t = S.d.object(forKey: "runStarted") as? Date {
            S.d.removeObject(forKey: "runStarted")
            let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm:ss"
            log("⚠️ Запуск \(f.string(from: t)) прервала iOS: программу усыпили до конца работы")
        }
    }

    // MARK: журнал

    func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm:ss"
        logLines.append("\(f.string(from: Date()))  \(s)")
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
        UserDefaults.standard.set(logLines, forKey: "log")
    }

    func clearLog() {
        logLines = []
        UserDefaults.standard.set(logLines, forKey: "log")
    }

    // MARK: переподключение

    /// Разбудить хотспот iPhone и подключить к нему iPad. Возвращает (успех, сообщение).
    @discardableResult
    /// budget — сколько секунд есть всего (Команды в фоне дают ~30 с, берём 25):
    /// каждая стадия режется по остатку, чтобы ответить причиной, а не быть убитыми iOS.
    func reconnect(source: String, auto: Bool = true, budget: TimeInterval? = nil) async -> (Bool, String) {
        // Пользователь сам отключился — не спамим окном «Подключиться?».
        if auto, S.isPaused {
            let msg = "Пауза \(S.pauseText)"
            log("⏸ Пропуск (\(source)): \(msg)")
            if !busy { state = .paused("Автозапуск \(S.pauseText).") }
            return (false, msg)
        }
        if busy { return (false, "Уже переподключаюсь") }
        if !auto { S.pausedUntil = nil }
        busy = true
        autoRun = auto
        skipRequested = false
        runID += 1
        let run = runID
        let deadline = budget.map { Date().addingTimeInterval($0) }
        func left() -> TimeInterval { deadline.map { $0.timeIntervalSinceNow } ?? .infinity }
        S.d.set(Date(), forKey: "runStarted")   // не дойдём до конца — значит, прервала iOS
        defer { busy = false; autoRun = false; runID += 1; S.d.removeObject(forKey: "runStarted") }

        // Автоматизация срабатывает на обрыв любой Wi‑Fi: если iPad сам сел
        // на знакомую сеть — хотспот не нужен.
        if auto {
            let grace = S.graceWifi
            if grace > 0 {
                let wait = min(TimeInterval(grace), max(0, left() - 15))   // оставить время на хотспот
                state = .working("Жду знакомую Wi‑Fi… (\(Int(wait)) с)")
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if skipRequested { return (false, "Пауза \(S.pauseText)") }
            }
            if await onWiFi() {
                let msg = "iPad уже на Wi‑Fi — хотспот не нужен"
                log("↪︎ Пропуск (\(source)): \(msg)")
                state = .idle
                return (false, msg)
            }
        }

        let target = S.targetDevice
        let attempts = S.wakeAttempts
        log("▶︎ Переподключение (\(source)), телефон: \(target.isEmpty ? "первый найденный" : "«\(target)»")")

        let outOfTime = "не уложился в \(Int(budget ?? 0)) с — столько iOS даёт команде в фоне"
        var lastError = outOfTime
        for attempt in 1...attempts {
            let wakeTime = min(TimeInterval(S.wakeTimeout), left() - 2)
            if wakeTime < 3 {
                if lastError != outOfTime { lastError += "; больше попыток не успеть за \(Int(budget ?? 0)) с фона" }
                break
            }
            state = .working("Бужу хотспот по Bluetooth… (попытка \(attempt) из \(attempts))")
            let (ssid, pw, err) = await wake(target: target, timeout: wakeTime, run: run)
            if skipRequested { return (false, "Пауза \(S.pauseText)") }
            guard let ssid, !ssid.isEmpty else {
                lastError = Self.explain(err ?? "телефон не отозвался")
                log("  попытка \(attempt): \(lastError)")
                if attempt < attempts, left() > 8 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                if skipRequested { return (false, "Пауза \(S.pauseText)") }
                continue
            }
            log("  хотспот разбужен: «\(ssid)»")
            S.d.set(ssid, forKey: "hotspotSSID")

            state = .working("Подключаюсь к «\(ssid)»… iOS спросит «Подключиться?»")
            let joinTime = left()
            let joined: JoinResult
            if joinTime.isFinite {
                joined = await race(max(1, joinTime - 1)) { await self.join(ssid: ssid, password: pw) }
                    ?? .failed("нет ответа на «Подключиться?» за \(Int(joinTime)) с — iPad заблокирован или окно не заметили")
            } else {
                joined = await join(ssid: ssid, password: pw)
            }
            switch joined {
            case .success:
                let msg = "iPad подключён к «\(ssid)»"
                log("✅ \(msg)")
                state = .ok(msg)
                return (true, msg)
            case .cancelled:
                return pause(reason: "«Отмена» в окне iOS")
            case .failed(let e):
                lastError = Self.explain(e)
                log("  подключение: \(lastError)")
                if attempt < attempts, left() > 8 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            }
        }
        let msg = "Не удалось: \(lastError)"
        log("❌ \(msg)")
        state = .failed(msg)
        return (false, msg)
    }

    /// Есть ли рабочее Wi‑Fi‑подключение прямо сейчас (без запроса геопозиции).
    private func onWiFi() async -> Bool {
        await withCheckedContinuation { cont in
            let m = NWPathMonitor(requiredInterfaceType: .wifi)
            m.pathUpdateHandler = { path in
                m.cancel()
                cont.resume(returning: path.status == .satisfied)
            }
            m.start(queue: .global())
        }
    }

    /// «Не сейчас» во время автозапуска.
    /// Пауза ставится сразу; цикл выйдет после ответа Bluetooth, не дойдя до окна «Подключиться?».
    func skip() {
        guard busy, !skipRequested else { return }
        skipRequested = true
        autoRun = false
        _ = pause(reason: "«Не сейчас»")
    }

    func resume() {
        S.pausedUntil = nil
        log("▶︎ Пауза снята")
        state = .idle
    }

    private func pause(reason: String) -> (Bool, String) {
        let m = S.pauseMinutes
        S.pausedUntil = m == 0 ? .distantFuture : Date().addingTimeInterval(TimeInterval(m * 60))
        let msg = "Автозапуск на паузе \(S.pauseText)"
        log("✋ \(reason) → \(msg)")
        state = .paused("Автозапуск \(S.pauseText).")
        return (false, msg)
    }

    /// Понятная причина вместо системного текста (оригинал — в скобках).
    static func explain(_ e: String) -> String {
        let l = e.lowercased()
        if l.contains("network is down") { return "телефон не поднял раздачу — нет сотовой сети или Режим модема занят (Network is down)" }
        if l.contains("ble cnx") { return "сбой Bluetooth‑связи с телефоном, повторю (BLE cnx error)" }
        if l.contains("timed out") || l.contains("timeout") { return "телефон не ответил вовремя (\(e))" }
        if l.contains("not connected") || l.contains("bluetooth is off") { return "Bluetooth выключен на iPad или iPhone (\(e))" }
        return e
    }

    /// Ждать op не дольше seconds; nil — не успели (op дорабатывает, его ответ игнорируется).
    private func race<T>(_ seconds: TimeInterval, _ op: @escaping @MainActor () async -> T) async -> T? {
        let once = OnceFlag()
        return await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            Task { @MainActor in
                let r = await op()
                if !once.done { once.done = true; cont.resume(returning: r) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if !once.done { once.done = true; cont.resume(returning: nil) }
            }
        }
    }

    private func wake(target: String, timeout: TimeInterval, run: Int) async -> (String?, String?, String?) {
        await withCheckedContinuation { cont in
            HotspotBridge.wakeTarget(target, timeout: timeout, log: { [weak self] line in
                // строки от прерванного запуска, пришедшие позже, не пишем
                guard let self, self.runID == run else { return }
                self.log("  \(line)")
            }) { ssid, pw, err in
                cont.resume(returning: (ssid, pw, err))
            }
        }
    }

    private enum JoinResult { case success, cancelled, failed(String) }

    private func join(ssid: String, password: String?) async -> JoinResult {
        let cfg: NEHotspotConfiguration
        if let password, !password.isEmpty {
            cfg = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        } else {
            cfg = NEHotspotConfiguration(ssid: ssid)
        }
        cfg.joinOnce = false
        do {
            try await NEHotspotConfigurationManager.shared.apply(cfg)
        } catch let e as NSError where e.domain == NEHotspotConfigurationErrorDomain {
            switch NEHotspotConfigurationError(rawValue: e.code) {
            case .alreadyAssociated: break
            case .userDenied: return .cancelled
            case .internal: return .failed("системная ошибка (нет разрешения Hotspot Configuration в подписи?)")
            default: return .failed(e.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
        // Проверяем, что реально сидим на хотспоте.
        for _ in 0..<5 {
            if await NEHotspotNetwork.fetchCurrent()?.ssid == ssid { return .success }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        return .failed("подключение не подтвердилось")
    }

    // MARK: проверка телефона

    func listDevices() async -> ([String], String?) {
        log("🔍 Поиск телефона по Bluetooth…")
        let r: ([String], String?) = await withCheckedContinuation { cont in
            HotspotBridge.listDevices(for: 8) { names, err in cont.resume(returning: (names, err)) }
        }
        log(r.0.isEmpty ? "  ничего не найдено\(r.1.map { ": \($0)" } ?? "")" : "  найдено: \(r.0.joined(separator: ", "))")
        return r
    }
}

/// Флаг «уже ответили» для race().
private final class OnceFlag { var done = false }

// MARK: - Обновления

enum Updates {
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    struct Release { let version: String; let page: URL; let ipa: URL? }

    /// Последний релиз iPad или ошибка.
    static func latest() async -> Result<Release, Error> {
        do {
            let url = URL(string: "https://api.github.com/repositories/\(kRepoID)/releases?per_page=100")!
            let (data, _) = try await URLSession.shared.data(from: url)
            let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            var best: Release?
            for r in list where r["draft"] as? Bool != true && r["prerelease"] as? Bool != true {
                guard let tag = r["tag_name"] as? String,
                      tag.range(of: #"^ipad-v\d+(\.\d+)*$"#, options: .regularExpression) != nil,
                      let page = (r["html_url"] as? String).flatMap({ URL(string: $0) }) else { continue }
                let v = String(tag.dropFirst("ipad-v".count))
                let assets = r["assets"] as? [[String: Any]] ?? []
                let ipa = assets.compactMap { a -> URL? in
                    guard let n = a["name"] as? String, n.hasSuffix(".ipa") else { return nil }
                    return (a["browser_download_url"] as? String).flatMap(URL.init(string:))
                }.first
                if best == nil || isNewer(v, than: best!.version) { best = Release(version: v, page: page, ipa: ipa) }
            }
            guard let best else { throw URLError(.badServerResponse) }
            return .success(best)
        } catch {
            return .failure(error)
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }
}
