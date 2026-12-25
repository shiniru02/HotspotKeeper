import SwiftUI
import AppIntents

@main
struct HotspotKeeperApp: App {
    @StateObject private var keeper = Keeper.shared
    @StateObject private var updates = UpdateCenter()

    init() { S.registerDefaults() }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                SettingsView()
            }
            .environmentObject(keeper)
            .environmentObject(updates)
            // Уведомление о новой версии — поверх всего интерфейса.
            .overlay(alignment: .top) { UpdateBanner().environmentObject(updates) }
            .sheet(item: $updates.shareFile) { url in ShareSheet(items: [url]) }
            .task { await updates.check(manual: false) }
            // Запасной путь для Команд: «Открыть URL» hotspotkeeper://reconnect
            .onOpenURL { url in
                guard url.host == "reconnect" else { return }
                Task { await keeper.reconnect(source: "ссылка") }
            }
        }
    }
}

// MARK: - Действие для Команд

struct ReconnectIntent: AppIntent {
    static var title: LocalizedStringResource = "Переподключить к хотспоту"
    static var description = IntentDescription("Будит Личную точку доступа iPhone по Bluetooth и подключает iPad. iOS спросит «Подключиться?».")
    static var openAppWhenRun: Bool = false

    /// Вкл. в автоматизации «при обрыве»: учитывает паузу и знакомую Wi‑Fi.
    /// Выкл. (быстрая команда) — переподключает сразу, как кнопка в программе.
    @Parameter(title: "Из автоматизации", default: false)
    var fromAutomation: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        S.registerDefaults()
        // 25 с: Команды дают действию в фоне ~30 с, иначе «не завершилась по неизвестной причине».
        let (_, msg) = await Keeper.shared.reconnect(
            source: fromAutomation ? "автоматизация" : "Команды", auto: fromAutomation, budget: 25)
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

struct KeeperShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReconnectIntent(),
                    phrases: ["Переподключить \(.applicationName)"],
                    shortTitle: "Переподключение",
                    systemImageName: "personalhotspot")
    }
}
