import Foundation
import SharedContracts
import SwiftUI

private struct GuideChapter: Decodable, Identifiable {
    struct Topic: Decodable, Identifiable {
        let title: String
        let body: String
        var id: String { title }
    }

    let id: String
    let title: String
    let icon: String
    let topics: [Topic]

    static func load(language: StudioLanguage) -> [Self] {
        // 指南和应用一同分发，使用界面语言，缺少对应资源时可查阅英文版。
        for locale in [language.locale.identifier, StudioLanguage.english.rawValue] {
            guard let url = Bundle.module.url(forResource: locale, withExtension: "json", subdirectory: "UserGuide"),
                  let data = try? Data(contentsOf: url),
                  let chapters = try? JSONDecoder().decode([Self].self, from: data),
                  !chapters.isEmpty else { continue }
            return chapters
        }
        return []
    }
}

/// 在宽屏上同时呈现目录和正文，在窄屏上点开章节阅读。
public struct StudioUserGuideView: View {
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @State private var selection: GuideChapter.ID?
    private let language: StudioLanguage
    private let theme: StudioTheme
    private let chapters: [GuideChapter]

    public init(language: StudioLanguage, theme: StudioTheme = .system) {
        self.language = language
        self.theme = theme
        let chapters = GuideChapter.load(language: language)
        self.chapters = chapters
        #if os(macOS)
        _selection = State(initialValue: chapters.first?.id)
        #endif
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(chapters) { chapter in
                    NavigationLink(value: chapter.id) {
                        Label(chapter.title, systemImage: chapter.icon)
                    }
                }
            }
            .navigationTitle(language.text("使用指南"))
            .navigationSplitViewColumnWidth(min: 176, ideal: 218, max: 265)
            #if os(iOS)
            .toolbar { closeButton }
            #endif
        } detail: {
            if let chapter = chapters.first(where: { $0.id == selection }) ?? chapters.first {
                chapterPage(chapter)
                    .id(chapter.id)
                    #if os(iOS)
                    .toolbar { closeButton }
                    #endif
            } else {
                ContentUnavailableView(language.text("无法打开使用指南"), systemImage: "book.closed")
            }
        }
        .navigationSplitViewStyle(.balanced)
        .preferredColorScheme(theme.colorScheme)
    }

    private func chapterPage(_ chapter: GuideChapter) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(chapter.title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                ForEach(chapter.topics) { topic in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(topic.title).font(.headline).accessibilityAddTraits(.isHeader)
                        Text(topic.body).font(.body).lineSpacing(4).textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    #if os(iOS)
    private var closeButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(language.text("完成")) { dismiss() }
        }
    }
    #endif
}
