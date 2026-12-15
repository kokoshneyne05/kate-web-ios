import SwiftUI
import WebKit
import UIKit
import Combine

private let accent = Color(red: 0.27, green: 0.39, blue: 0.54)

enum KateSection: String, CaseIterable, Identifiable {
    case news, messages, friends, profile
    var id: String { rawValue }
    var title: String {
        switch self {
        case .news: "Новости"
        case .messages: "Сообщения"
        case .friends: "Друзья"
        case .profile: "Профиль"
        }
    }
    var symbol: String {
        switch self {
        case .news: "newspaper"
        case .messages: "bubble.left"
        case .friends: "person.2"
        case .profile: "person.crop.circle"
        }
    }
    var route: String {
        switch self {
        case .news: "/feed"
        case .messages: "/im"
        case .friends: "/friends"
        case .profile: "/"
        }
    }
    var url: URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = "m.vk.com"
        c.path = route
        return c.url!
    }
}

@MainActor
final class VKSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    @Published private(set) var progress: Double = 0
    @Published private(set) var loading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var error: String?
    private var destination: URL?
    private var activeNavigation: WKNavigation?
    private var events: [NSKeyValueObservation] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.keyboardDismissMode = .interactive
        events.append(web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.progress = self.web.estimatedProgress
            }
        })
        events.append(web.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.canGoBack = self.web.canGoBack
            }
        })
    }

    func open(_ section: KateSection) {
        destination = section.url
        error = nil
        progress = 0
        loading = true
        activeNavigation = web.load(URLRequest(url: section.url))
    }

    func retry() {
        error = nil
        progress = 0
        loading = true
        if let url = destination {
            activeNavigation = web.load(URLRequest(url: url))
        } else {
            open(.news)
        }
    }

    func back() {
        if web.canGoBack {
            error = nil
            activeNavigation = web.goBack()
        }
    }

    static func allowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        return ["vk.com", "vk.ru"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.targetFrame?.isMainFrame == false { return .allow }
        if Self.allowed(url) { return .allow }
        if action.navigationType == .linkActivated, url.scheme?.lowercased() == "https" {
            await UIApplication.shared.open(url)
        } else {
            loading = false
            if web.url == nil { error = "ВК перенаправил страницу на другой сайт." }
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, Self.allowed(url) {
            activeNavigation = webView.load(action.request)
        }
        return nil
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activeNavigation = navigation
        loading = true
        error = nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let activeNavigation, activeNavigation !== navigation { return }
        loading = false
        error = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        fail(navigation, error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        fail(navigation, error)
    }
    private func fail(_ navigation: WKNavigation?, _ underlying: any Error) {
        if let activeNavigation, activeNavigation !== navigation { return }
        let e = underlying as NSError
        guard !(e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) else { return }
        loading = false
        error = "Не удалось открыть ВК. Проверь интернет и попробуй снова."
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        error = "Страница закрылась. Можно открыть её заново."
    }
}

struct WebSurface: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct MainView: View {
    @StateObject private var session = VKSession()
    @State private var section: KateSection?
    @State private var about = false
    @AppStorage("preferDark") private var preferDark = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .top) {
                WebSurface(web: session.web)
                    .opacity(section != nil && session.error == nil ? 1 : 0)
                    .accessibilityHidden(section == nil || session.error != nil)
                if section == nil { start }
                else if let error = session.error { errorPage(error) }
                if session.loading && section != nil {
                    ProgressView(value: max(session.progress, 0.03))
                        .tint(accent).accessibilityLabel("Загрузка страницы")
                }
            }
            Divider()
            tabs
        }
        .background(Color(uiColor: .systemBackground))
        .preferredColorScheme(preferDark ? .dark : nil)
        .sheet(isPresented: $about) { aboutView }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                if session.canGoBack && section != nil { session.back() }
                else if section != nil { section = nil }
                else { about = true }
            } label: {
                Image(systemName: section == nil ? "line.3.horizontal" : "chevron.left")
                    .font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 48)
            }
            .accessibilityLabel(section == nil ? "Меню" : "Назад")
            Text(section?.title ?? "Kate")
                .font(.system(size: 21, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if section != nil {
                Button { session.retry() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 40, height: 48)
                }.accessibilityLabel("Обновить")
            }
            Menu {
                Button("Главная", systemImage: "house") { section = nil }
                Toggle("Тёмная тема", systemImage: "moon", isOn: $preferDark)
                Button("О приложении", systemImage: "info.circle") { about = true }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 48)
            }.accessibilityLabel("Настройки")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .frame(minHeight: 52)
        .background { accent.ignoresSafeArea(edges: .top) }
    }

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("ВКонтакте")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.top, 23).padding(.bottom, 10)
                    .accessibilityAddTraits(.isHeader)
                Divider()
                ForEach(KateSection.allCases) { entry in
                    Button { select(entry) } label: {
                        HStack(spacing: 16) {
                            Image(systemName: entry.symbol)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(accent)
                                .frame(width: 23)
                            Text(entry.title).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 18).frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider().padding(.leading, 56)
                }
                Text("Вход и страницы ВК открываются внутри приложения.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(18)
            }.frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemBackground))
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(KateSection.allCases) { entry in
                Button { select(entry) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: entry.symbol).font(.system(size: 19, weight: .medium))
                        Text(entry.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(section == entry ? accent : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 49)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(section == entry ? .isSelected : [])
            }
        }.background(Color(uiColor: .secondarySystemBackground))
    }

    private func select(_ entry: KateSection) {
        if section != entry || session.error != nil { session.open(entry) }
        section = entry
    }

    private func errorPage(_ error: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.slash").font(.title2).foregroundStyle(.secondary)
            Text(error).multilineTextAlignment(.center)
            Button("Попробовать снова") { session.retry() }.buttonStyle(.bordered)
            Link("Открыть ВК в Safari", destination: section?.url ?? KateSection.news.url)
                .font(.footnote)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }

    private var aboutView: some View {
        NavigationStack {
            List {
                SwiftUI.Section("Клиент") {
                    Text("Kate Web для iOS")
                    Text("Неофициальная версия в стиле Kate Mobile. Интерфейс написан для iOS, а данные показывает сайт ВК.")
                }
                SwiftUI.Section("Вход") {
                    Text("Приложение не читает пароль или токены. Сессия ВК хранится локально в WebKit.")
                }
            }
            .navigationTitle("О приложении")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { about = false } } }
        }
    }
}

@main
struct KateWebApp: App {
    var body: some Scene { WindowGroup { MainView() } }
}
