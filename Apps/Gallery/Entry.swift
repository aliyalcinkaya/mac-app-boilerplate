import AppKit
import ShellCore
import ShellUI
import SwiftUI

/// A page of entries under one title. A link such as `states/toast` scrolls to that entry.
struct GalleryPage: View {
    let section: Topic
    @Environment(WindowModel.self) private var window

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    PageTitle(section.title)
                    content
                }
                .padding(24)
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: window.route) { if let item = window.route.item { scroll.scrollTo(item, anchor: .top) } }
        }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .frame: FrameParts()
        case .chatParts: ChatParts()
        case .states: StateParts()
        case .numbers: NumberParts()
        case .lists: ListParts()
        case .connections: ConnectionParts()
        case .setup: SetupParts()
        case .settings: SettingsParts()
        case .web: WebParts()
        }
    }
}

/// The page's name, with the theme and the accent every part follows.
struct PageTitle: View {
    private let title: LocalizedStringResource
    @Environment(AppModel.self) private var app
    init(_ title: LocalizedStringResource) { self.title = title }

    var body: some View {
        @Bindable var settings = app.settings
        ViewThatFits(in: .horizontal) {
            HStack { heading; Spacer(); looks(settings) }
            VStack(alignment: .leading) { heading; looks(settings) }
        }
    }

    private var heading: some View { Text(title).font(.title.bold()).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader) }

    private func looks(_ settings: ShellSettings) -> some View {
        @Bindable var settings = settings
        return HStack(spacing: 16) {
            Picker("Theme", selection: $settings.theme) { ForEach(ThemeChoice.allCases, id: \.self) { Text(verbatim: $0.rawValue.capitalized) } }
            Picker("Accent", selection: $settings.accent) { ForEach(AccentChoice.allCases, id: \.self) { Text(verbatim: $0.rawValue.capitalized) } }
        }
        .fixedSize()
    }
}

/// One part: its name, the controls that change it, the part itself, and where to find its code.
struct Entry<Variants: View, Live: View>: View {
    private let part: Part, note: LocalizedStringResource, usage: String
    private let variants: Variants, live: Live

    init(_ part: Part, _ note: LocalizedStringResource, file: String = #fileID, line: Int = #line,
         @ViewBuilder variants: () -> Variants = { EmptyView() }, @ViewBuilder live: () -> Live) {
        self.part = part; self.note = note; usage = "Apps/\(file):\(line)"
        self.variants = variants(); self.live = live()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(part.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if Variants.self != EmptyView.self { HStack(spacing: 12) { variants }.fixedSize() }
            // Several buttons stand beside each other; anything else is one view.
            HStack(alignment: .top, spacing: 12) { live }
            HStack(spacing: 16) { SourcePath("Part", part.file); SourcePath("Used here", usage) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(part.rawValue)
        Divider()
    }
}

private struct SourcePath: View {
    private let label: LocalizedStringKey, path: String
    @Environment(WindowModel.self) private var window
    init(_ label: LocalizedStringKey, _ path: String) { self.label = label; self.path = path }

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
            Text(verbatim: path).monospaced().textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Button("Copy Path", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
                window.toast = Toast("Copied")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy Path")
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

extension View {
    /// The edge of a part that normally fills a window.
    func framed(height: CGFloat?) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity).frame(height: height)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(.rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
    }
}

/// A window's worth of state for a part that lives inside a gallery page: its own route, chat and toast.
/// Links that leave the part open in the real window.
struct Stage<Content: View>: View {
    private let height: CGFloat, content: Content, model: WindowModel
    @Environment(WindowModel.self) private var window
    init(_ model: WindowModel, height: CGFloat, @ViewBuilder content: () -> Content) { self.model = model; self.height = height; self.content = content() }

    var body: some View {
        content.shellToasts().environment(model).framed(height: height)
            .onAppear { model.window = window.window }
            .onChange(of: model.route) { old, route in
                guard route.page != old.page else { return }
                window.go(route); model.back()
            }
            .onChange(of: model.sheet) { if let sheet = model.sheet { model.sheet = nil; window.sheet = sheet } }
    }
}

struct OverviewPage: View {
    @Environment(WindowModel.self) private var window
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageTitle("Overview")
                Text("Every reusable part of the shell, live, with made-up data. Nothing here leaves this Mac, and it starts fresh each time you open it. The window around this page is the shell’s own frame.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TipCard("gallery-search", "Press **⌘K** and type a part’s name to go straight to it.")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(Topic.allCases, id: \.self) { section in
                        GroupBox {
                            VStack(alignment: .leading, spacing: 6) {
                                Label { Text(section.title) } icon: { Image(systemName: section.symbol).foregroundStyle(.tint) }
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                ForEach(section.parts, id: \.self) { part in
                                    Button { window.go(Route(section.rawValue, item: part.rawValue)) } label: { Text(part.title) }.buttonStyle(.link)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
