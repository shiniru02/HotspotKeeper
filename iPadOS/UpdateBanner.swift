import SwiftUI

/// Проверка обновлений, скачивание .ipa и «Поделиться» файлом.
@MainActor
final class UpdateCenter: ObservableObject {
    @Published var available: Updates.Release?
    @Published var showBanner = false
    @Published var checking = false
    @Published var downloading = false
    @Published var statusText: String?
    @Published var shareFile: URL?

    /// Версия, которую скрыли кнопкой «Позже», — баннер о ней больше не всплывает.
    @AppStorage("skippedVersion") private var skipped = ""

    func check(manual: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        switch await Updates.latest() {
        case .success(let r):
            if Updates.isNewer(r.version, than: Updates.currentVersion) {
                available = r
                statusText = "Доступна версия \(r.version)."
                if manual || r.version != skipped { withAnimation(.spring) { showBanner = true } }
            } else {
                available = nil
                statusText = "Установлена последняя версия."
            }
        case .failure:
            if manual { statusText = "Не удалось проверить (нет интернета?)." }
        }
    }

    func later() {
        if let v = available?.version { skipped = v }
        withAnimation(.spring) { showBanner = false }
    }

    /// Качает .ipa и сразу открывает «Поделиться» (AirDrop на Mac, Файлы, Sideloadly…).
    func download() async {
        guard let r = available else { return }
        guard let ipa = r.ipa else { await UIApplication.shared.open(r.page); return }
        downloading = true
        statusText = "Скачиваю \(r.version)…"
        defer { downloading = false }
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: ipa)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw URLError(.badServerResponse) }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(ipa.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            statusText = "Скачано: \(dest.lastPathComponent)."
            withAnimation(.spring) { showBanner = false }
            shareFile = dest
        } catch {
            statusText = "Не скачалось: \(error.localizedDescription)"
        }
    }
}

/// Карточка поверх интерфейса, как уведомление.
struct UpdateBanner: View {
    @EnvironmentObject var updates: UpdateCenter

    var body: some View {
        if updates.showBanner, let r = updates.available {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Новая версия \(r.version)").font(.headline)
                    Text("Скачать .ipa и сразу поделиться файлом.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Позже") { updates.later() }
                    .buttonStyle(.bordered)
                Button {
                    Task { await updates.download() }
                } label: {
                    if updates.downloading { ProgressView().frame(minWidth: 90) }
                    else { Text("Скачать…").frame(minWidth: 90) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(updates.downloading)
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
            .frame(maxWidth: 620)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
