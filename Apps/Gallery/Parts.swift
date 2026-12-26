import Foundation

/// The pages of the gallery.
enum Topic: String, CaseIterable {
    case frame, chatParts = "chat-parts", states, numbers, lists, connections, setup, settings = "settings-rows", web

    var title: LocalizedStringResource {
        switch self {
        case .frame: "Window frame"
        case .chatParts: "Chat parts"
        case .states: "States and toasts"
        case .numbers: "Charts and tables"
        case .lists: "Lists and editors"
        case .connections: "Connections"
        case .setup: "Setup and updates"
        case .settings: "Settings rows"
        case .web: "Web panel"
        }
    }
    var symbol: String {
        switch self {
        case .frame: "macwindow"
        case .chatParts: "text.bubble"
        case .states: "exclamationmark.bubble"
        case .numbers: "chart.bar"
        case .lists: "list.bullet.rectangle"
        case .connections: "point.3.connected.trianglepath.dotted"
        case .setup: "arrow.triangle.2.circlepath"
        case .settings: "switch.2"
        case .web: "globe"
        }
    }
    var parts: [Part] { Part.allCases.filter { $0.section == self } }
}

/// Every part on show, and the file that holds it.
enum Part: String, CaseIterable {
    case sidebar, palette, capture, jobs, waiting
    case chatPane, approval, chatPieces
    case loading, empty, error, offline, toast
    case stats, tip, steps, barChart, lineChart, stackedBarChart, areaChart, pieChart, table, export
    case listDetail, notes, code
    case connectionCards
    case updates, firstRun, sheets, licence
    case settingsPage, ownRows
    case webPanel

    private var info: (section: Topic, title: LocalizedStringResource, file: String) {
        switch self {
        case .sidebar: (.frame, "Sidebar", "ShellSidebar/Sidebar.swift")
        case .palette: (.frame, "Command palette", "ShellUI/Frame/CommandPalette.swift")
        case .capture: (.frame, "Quick capture", "ShellUI/Frame/QuickCapture.swift")
        case .jobs: (.frame, "Running jobs", "ShellCore/System.swift")
        case .waiting: (.frame, "Waiting for you", "ShellUI/Chat/ApprovalCard.swift")
        case .chatPane: (.chatParts, "Chat pane", "ShellUI/Chat/ChatViews.swift")
        case .approval: (.chatParts, "Approval card", "ShellUI/Chat/ApprovalCard.swift")
        case .chatPieces: (.chatParts, "Bubble, reply and composer", "ShellChatUI/ChatChrome.swift")
        case .loading: (.states, "Loading", "ShellUI/Parts/States.swift")
        case .empty: (.states, "Empty", "ShellUI/Parts/States.swift")
        case .error: (.states, "Error", "ShellUI/Parts/States.swift")
        case .offline: (.states, "Offline", "ShellUI/Parts/States.swift")
        case .toast: (.states, "Toast", "ShellUI/Parts/Toasts.swift")
        case .stats: (.numbers, "Stat tiles", "ShellUI/Parts/Home.swift")
        case .tip: (.numbers, "Tip card", "ShellUI/Parts/Home.swift")
        case .steps: (.numbers, "First steps", "ShellUI/Parts/Home.swift")
        case .barChart: (.numbers, "Bar chart", "ShellCharts/SeriesChart.swift")
        case .lineChart: (.numbers, "Line chart", "ShellCharts/SeriesChart.swift")
        case .stackedBarChart: (.numbers, "Stacked bar chart", "ShellCharts/MoreCharts.swift")
        case .areaChart: (.numbers, "Area chart", "ShellCharts/MoreCharts.swift")
        case .pieChart: (.numbers, "Pie chart", "ShellCharts/MoreCharts.swift")
        case .table: (.numbers, "Table", "ShellCharts/DataTable.swift")
        case .export: (.numbers, "Export menu", "ShellUI/Parts/Exports.swift")
        case .listDetail: (.lists, "List and detail", "ShellUI/Parts/ListDetailPage.swift")
        case .notes: (.lists, "Notes editor", "ShellEditor/NotesEditor.swift")
        case .code: (.lists, "Code field", "ShellEditor/CodeField.swift")
        case .connectionCards: (.connections, "Integrations page", "ShellUI/Connections/ConnectionsPage.swift")
        case .updates: (.setup, "Update banner", "ShellUI/Setup/UpdateViews.swift")
        case .firstRun: (.setup, "First run", "ShellUI/Setup/FirstRunView.swift")
        case .sheets: (.setup, "Sheets", "ShellUI/Setup/ShellSheets.swift")
        case .licence: (.setup, "License", "ShellUI/Setup/LicenceControls.swift")
        case .settingsPage: (.settings, "Settings page", "ShellUI/Settings/SettingsPage.swift")
        case .ownRows: (.settings, "Your own section", "ShellUI/Model/Registration.swift")
        case .webPanel: (.web, "Web panel", "ShellWeb/WebPanel.swift")
        }
    }
    var section: Topic { info.section }
    var title: LocalizedStringResource { info.title }
    var file: String { "Sources/" + info.file }
}
