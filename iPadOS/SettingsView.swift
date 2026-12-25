import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var keeper: Keeper
    @AppStorage("targetDevice") private var target = ""
    @AppStorage("wakeTimeout") private var wakeTimeout = 25
    @AppStorage("wakeAttempts") private var wakeAttempts = 3
    @AppStorage("pauseMinutes") private var pauseMinutes = 60
    @AppStorage("graceWifi") private var graceWifi = 5

    @State private var sheet: InfoSheet?
    @State private var searching = false
    @State private var found: [String]?
    @State private var updateText: String?
    @State private var updateURL: URL?
    @State private var checkingUpdate = false
    @State private var shareURL: URL?

    var body: some View {
        Form {
            // Автозапуск — первым: без него страж не сработает при обрыве.
            Section {
                row("Быстрая команда", "«\(Setup.shortcutName)» в Командах.") {
                    Button("Добавить…") { share(.manual) }
                }
                row("Автоматизация", "Сама запускается при обрыве Wi‑Fi.") {
                    Button("Добавить…") { share(.auto) }
                }
            } header: {
                Text("Автозапуск")
            } footer: {
                Text("Автоматизацию iOS добавляет выключенной — включи её в Командах → Автоматизация.")
            }

            // Статус
            Section {
                HStack(spacing: 14) {
                    Image(systemName: keeper.state.symbol)
                        .font(.system(size: 30))
                        .foregroundStyle(keeper.state.color)
                        .frame(width: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(keeper.state.title).font(.headline)
                        Text(keeper.state.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if case .working = keeper.state { ProgressView() }
                }
                .padding(.vertical, 6)
                if keeper.autoRun {
                    Button { keeper.skip() } label: {
                        Label("Не сейчас", systemImage: "pause.circle")
                    }
                } else {
                    Button {
                        Task { await keeper.reconnect(source: "вручную", auto: false) }
                    } label: {
                        Label("Подключиться сейчас", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(isWorking)
                }
                if case .paused = keeper.state {
                    Button { keeper.resume() } label: {
                        Label("Снять паузу", systemImage: "play.circle")
                    }
                }
            }

            Section("Телефон") {
                row("Имя iPhone", "Имя из списка Bluetooth.") {
                    TextField(suggested ?? "первый найденный", text: $target)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(maxWidth: 260)
                }
                row("Проверить телефон", "Найти iPhone по Bluetooth.") {
                    if searching { ProgressView() } else {
                        Button("Проверить…") { Task { await search() } }
                    }
                }
                if let found {
                    if found.isEmpty {
                        Text("Не найден. Bluetooth включён, iPhone рядом, тот же Apple ID?")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(found, id: \.self) { name in
                            Button {
                                target = name
                            } label: {
                                HStack {
                                    Text(name).foregroundStyle(.primary)
                                    Spacer()
                                    if norm(name) == norm(target) {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    } else {
                                        Text("Выбрать").font(.footnote).foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section("Переподключение") {
                row("Ждать знакомую Wi‑Fi", "Дать iPad подключиться к Wi‑Fi перед хотспотом.") {
                    Stepper(graceWifi == 0 ? "Нет" : "\(graceWifi) с", value: $graceWifi, in: 0...30, step: 5).fixedSize()
                }
                row("Ждать ответ телефона", "Предел ожидания по Bluetooth.") {
                    Stepper("\(wakeTimeout) с", value: $wakeTimeout, in: 5...60, step: 5).fixedSize()
                }
                row("Попыток пробуждения", nil) {
                    Stepper("\(wakeAttempts)", value: $wakeAttempts, in: 1...5).fixedSize()
                }
                row("Пауза после отмены", "Сам отключился — автозапуск молчит.") {
                    Picker("", selection: $pauseMinutes) {
                        Text("15 мин").tag(15)
                        Text("1 час").tag(60)
                        Text("3 часа").tag(180)
                        Text("До ручного").tag(0)
                    }
                    .labelsHidden().fixedSize()
                }
            }

            Section("Программа") {
                row("Версия", nil) { Text(Updates.currentVersion).foregroundStyle(.secondary) }
                row("Обновления", updateText ?? "Проверить новую версию на GitHub.") {
                    if checkingUpdate { ProgressView() }
                    else if let updateURL { Link("Открыть…", destination: updateURL) }
                    else { Button("Проверить") { Task { await checkUpdate() } } }
                }
                NavigationLink {
                    LogView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Журнал работы")
                        Text("Что делал страж.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                row("О программе", "Как устроено.") {
                    Button("Показать…") { sheet = .about }
                }
                row("Влияние на батарею", "Что тратит хотспот.") {
                    Button("Подробнее…") { sheet = .battery }
                }
            }
        }
        .navigationTitle("HotspotKeeper")
        .sheet(item: $sheet) { s in
            InfoSheetView(kind: s)
        }
        .sheet(item: $shareURL) { url in ShareSheet(items: [url]) }
        // Имя телефона подставляется само: ищем iPhone при первом открытии.
        .task { if target.isEmpty && found == nil { await search() } }
    }

    private var suggested: String? { found?.first }

    private func share(_ kind: Setup.Kind) {
        do { shareURL = try Setup.shortcutFile(kind) }
        catch { keeper.log("Команда: \(error.localizedDescription)") }
    }

    private var isWorking: Bool {
        if case .working = keeper.state { return true }
        return false
    }

    private func norm(_ s: String) -> String { s.replacingOccurrences(of: " ", with: "").lowercased() }

    private func search() async {
        searching = true
        found = nil
        let (names, _) = await keeper.listDevices()
        found = names
        searching = false
        if target.isEmpty, names.count == 1 { target = names[0] }
    }

    private func checkUpdate() async {
        checkingUpdate = true
        defer { checkingUpdate = false }
        switch await Updates.latest() {
        case .success(let (ver, url)):
            if Updates.isNewer(ver, than: Updates.currentVersion) {
                updateText = "Доступна версия \(ver)."
                updateURL = url
            } else {
                updateText = "Установлена последняя версия."
            }
        case .failure:
            updateText = "Не удалось проверить (нет интернета?)."
        }
    }

    /// Строка в стиле System Settings: заголовок + описание слева, контрол справа.
    @ViewBuilder
    private func row<C: View>(_ title: String, _ subtitle: String?, @ViewBuilder control: () -> C) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            control()
        }
    }
}

// MARK: - Журнал

struct LogView: View {
    @EnvironmentObject var keeper: Keeper

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if keeper.logLines.isEmpty {
                        Text("Журнал пуст.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(keeper.logLines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .padding()
            }
            .onAppear { proxy.scrollTo(keeper.logLines.count - 1, anchor: .bottom) }
        }
        .navigationTitle("Журнал работы")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Копировать") { UIPasteboard.general.string = keeper.logLines.joined(separator: "\n") }
                Button("Очистить", role: .destructive) { keeper.clearLog() }
            }
        }
    }
}

// MARK: - Справка

enum InfoSheet: String, Identifiable {
    case battery, about
    var id: String { rawValue }
}

struct InfoSheetView: View {
    let kind: InfoSheet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(.init(text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }

    private var title: String {
        switch kind {
        case .battery: return "Влияние на батарею"
        case .about: return "О программе"
        }
    }

    private var text: String {
        switch kind {
        case .battery:
            return """
            **iPhone.** Главный расход — сама раздача: iPhone работает одновременно сотовым модемом и Wi‑Fi‑роутером. По оценкам пользователей (не данные Apple) это ≈ 8–20% заряда в час, в зависимости от модели, трафика и сигнала. От программы это не зависит: ручное подключение тратит столько же.

            **iPad.** Страж не работает в фоне постоянно: он запускается только при обрыве (из Команд или кнопкой) и живёт несколько секунд. Bluetooth‑поиск включается только на это время. Расход пренебрежимо мал.
            """
        case .about:
            return """
            **HotspotKeeper для iPad** — возвращает iPad на Личный хотспот iPhone при обрыве.

            **Как работает**
            1. Приватный системный фреймворк Sharing (`SFRemoteHotspotSession`) находит iPhone по Bluetooth и будит его хотспот — так же, как это делает меню Wi‑Fi. В ответ приходят имя сети и пароль.
            2. `NEHotspotConfiguration` подключает iPad к этой сети (iOS спрашивает подтверждение).

            **Требования**
            • iPhone и iPad с одним Apple ID или в одной семье, Bluetooth включён на обоих.
            • Установка своим сертификатом разработчика: в профиле нужны возможности **Hotspot Configuration** и **Access WiFi Information**.

            Версия для Mac: github.com/shiniru02/HotspotKeeper
            """
        }
    }
}

// MARK: - Автозапуск

enum Setup {
    static let shortcutName = "Переподключение"
    static let automationName = "Переподключение при обрыве"

    /// manual — просто команда; auto — с условием «iPad отключается от Wi‑Fi»:
    /// при добавлении Команды сразу заводят её как автоматизацию.
    enum Kind { case manual, auto }

    /// Подписанные команды лежат в бандле (подписаны на Mac при сборке).
    /// Копируем с понятным именем — так оно видно в окне «Добавить команду».
    static func shortcutFile(_ kind: Kind) throws -> URL {
        let res = kind == .auto ? "Auto" : "Reconnect"
        guard let src = Bundle.main.url(forResource: res, withExtension: "shortcut") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let name = kind == .auto ? automationName : shortcutName
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).shortcut")
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.copyItem(at: src, to: dst)
        return dst
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
