import AppKit
import CoreTransferable
import ShellCore
import SwiftUI
import UniformTypeIdentifiers

/// One chart or table, ready to leave the app: its numbers, and its picture when it is not a plain table.
public struct ExportPart {
    public var title: LocalizedStringResource
    public var table: TableData
    public var formats: [String: ValueFormat]
    public var chart: AnyView?
    public init(title: LocalizedStringResource, table: TableData, formats: [String: ValueFormat] = [:], chart: AnyView? = nil) {
        self.title = title; self.table = table; self.formats = formats; self.chart = chart
    }
}

/// A chart or table that can go into a report file.
public protocol Exportable { var part: ExportPart { get } }

/// Turns charts and tables into files. Always on white, whatever the app's theme, so it prints well.
public struct ExportDocument {
    public enum Kind: String, CaseIterable, Sendable {
        case pdf, csv, png
        public nonisolated var type: UTType { switch self { case .pdf: .pdf; case .csv: .commaSeparatedText; case .png: .png } }
    }

    public var title: String
    public var parts: [ExportPart]
    public var accent: Color
    public init(title: String, parts: [ExportPart], accent: Color = .accentColor) { self.title = title; self.parts = parts; self.accent = accent }

    /// A safe file name without an extension.
    public var fileName: String { Self.fileName(title) }
    static func fileName(_ title: String) -> String {
        let clean = title.map { "/:\\\0".contains($0) || $0.isNewline ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces.union(["."]))
        return clean.isEmpty ? "Export" : String(clean.prefix(100))
    }

    /// The contents of each file: one, or one per table for CSV.
    public func files(_ kind: Kind) throws -> [(name: String, data: Data)] {
        switch kind {
        case .pdf: return [("\(fileName).pdf", try pdf())]
        case .png: return [("\(fileName).png", try png())]
        case .csv:
            var used: Set<String> = []
            return parts.map { part in
                let base = parts.count == 1 ? fileName : Self.fileName("\(title) - \(String(localized: part.title))")
                var name = base, count = 2
                while !used.insert(name.lowercased()).inserted { name = "\(base) \(count)"; count += 1 }
                return ("\(name).csv", Data(part.table.csv.utf8))
            }
        }
    }

    /// Writes the files and returns where they are.
    @discardableResult public func write(_ kind: Kind, to folder: URL) throws -> [URL] {
        try files(kind).map { file in
            let url = folder.appending(path: file.name)
            try file.data.write(to: url, options: .atomic)
            return url
        }
    }

    /// Files for Quick Look, sharing and dragging, in a folder that macOS empties by itself.
    public func temporaryFiles(_ kind: Kind) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Exports/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try write(kind, to: folder)
    }

    public func copyImage(to pasteboard: NSPasteboard = .general) throws {
        let png = try png()
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else { throw ShellError(.failed, String(localized: "The image could not be copied.")) }
    }

    public func copyCSV(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(parts.map(\.table.csv).joined(separator: "\r\n"), forType: .string)
    }

    // MARK: Drawing

    static let imageRows = 50
    private static let margin = 36.0, pageHeight = 792.0, rowHeight = 18.0, chartHeight = 260.0, titleHeight = 30.0

    private var width: Double {
        // Wide tables get a wide page rather than losing columns.
        max(612, Double(parts.filter { $0.chart == nil }.map(\.table.columns.count).max() ?? 0) * 96 + Self.margin * 2)
    }

    static func moreRows(_ count: Int) -> AttributedString { AttributedString(localized: "^[\(count) more row](inflect: true)") }

    func png() throws -> Data {
        let content = VStack(alignment: .leading, spacing: 0) {
            ForEach(parts.indices, id: \.self) { index in
                let part = parts[index]
                heading(String(localized: part.title))
                if let chart = part.chart { chart.padding(.top, 8).frame(height: Self.chartHeight) }
                else {
                    rows(part, 0..<min(Self.imageRows, part.table.rows.count))
                    if part.table.rows.count > Self.imageRows { Text(Self.moreRows(part.table.rows.count - Self.imageRows)).foregroundStyle(.secondary).padding(.top, 6) }
                }
                if index < parts.count - 1 { Color.clear.frame(height: 20) }
            }
        }
        let renderer = ImageRenderer(content: page(content).padding(Self.margin / 2).background(.white))
        renderer.scale = 2
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ShellError(.failed, String(localized: "The picture could not be made."))
        }
        return data
    }

    func pdf() throws -> Data {
        let pages = pages(), data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: Self.pageHeight)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else {
            throw ShellError(.failed, String(localized: "The PDF could not be made."))
        }
        for (number, blocks) in pages.enumerated() {
            let content = VStack(alignment: .leading, spacing: 0) {
                ForEach(blocks.indices, id: \.self) { blocks[$0].view }
                Spacer(minLength: 0)
                if pages.count > 1 { Text("Page \(number + 1) of \(pages.count)").font(.system(size: 9)).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
            }
            ImageRenderer(content: page(content).padding(Self.margin).frame(width: width, height: Self.pageHeight)).render { _, draw in
                context.beginPDFPage(nil)
                draw(context)
                context.endPDFPage()
            }
        }
        context.closePDF()
        return data as Data
    }

    private struct Block { var height: Double; var view: AnyView }

    /// Fills pages from the top. A chart moves to the next page whole; a table goes on there, under its header again.
    private func pages() -> [[Block]] {
        let room = Self.pageHeight - Self.margin * 2 - 20
        var pages: [[Block]] = [[]], left = room
        func add(_ height: Double, _ view: some View) { pages[pages.count - 1].append(Block(height: height, view: AnyView(view.frame(height: height, alignment: .top)))); left -= height }
        func newPage() { if !pages[pages.count - 1].isEmpty { pages.append([]); left = room } }
        add(34, Text(verbatim: title).font(.system(size: 20, weight: .bold)))
        for part in parts {
            let name = String(localized: part.title)
            if left < Self.titleHeight + (part.chart != nil ? Self.chartHeight : Self.rowHeight * 3) { newPage() }
            if name != title || parts.count > 1 { add(Self.titleHeight, heading(name)) }
            if let chart = part.chart { add(Self.chartHeight, chart.padding(.top, 8)); add(16, Color.clear); continue }
            var next = 0
            repeat {
                if left < Self.rowHeight * 2 { newPage() }
                let count = min(part.table.rows.count - next, Int(left / Self.rowHeight) - 1)
                add(Self.rowHeight * Double(count + 1), rows(part, next..<(next + count)))
                next += count
            } while next < part.table.rows.count
            add(min(16, max(0, left)), Color.clear)
        }
        return pages
    }

    private func heading(_ text: String) -> some View { Text(verbatim: text).font(.system(size: 13, weight: .semibold)).frame(height: Self.titleHeight, alignment: .leading) }

    private func rows(_ part: ExportPart, _ range: Range<Int>) -> some View {
        let columns = part.table.columns
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(columns.indices, id: \.self) { column in
                    Text(verbatim: columns[column].name).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: part.table.isNumber(column) ? .trailing : .leading)
                }
            }
            .frame(height: Self.rowHeight)
            .overlay(alignment: .bottom) { Color(white: 0.6).frame(height: 0.5) }
            ForEach(range, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(columns.indices, id: \.self) { column in
                        CellText(value: part.table.rows[row].indices.contains(column) ? part.table.rows[row][column] : .null, format: DataTable.format(columns[column].name, part.formats))
                            .frame(maxWidth: .infinity, alignment: part.table.isNumber(column) ? .trailing : .leading)
                    }
                }
                .frame(height: Self.rowHeight)
                .overlay(alignment: .bottom) { Color(white: 0.85).frame(height: 0.5) }
            }
        }
        .font(.system(size: 10))
    }

    private func page(_ content: some View) -> some View {
        content.frame(width: width - Self.margin * 2, alignment: .leading).tint(accent).foregroundStyle(.black, Color(white: 0.35), Color(white: 0.6)).environment(\.colorScheme, .light)
    }
}

/// A file made only when another app asks for it, for sharing and dragging.
public struct ExportFile: Transferable, Sendable {
    private let document: ExportDocument
    private let kind: ExportDocument.Kind
    public init(_ document: ExportDocument, _ kind: ExportDocument.Kind) { self.document = document; self.kind = kind }

    nonisolated private func send(_ wanted: ExportDocument.Kind) async throws -> SentTransferredFile {
        let files = try await MainActor.run { try document.temporaryFiles(wanted) }
        guard let first = files.first else { throw ShellError(.failed, String(localized: "There is nothing to export.")) }
        return SentTransferredFile(first)
    }

    public nonisolated static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { try await $0.send(.pdf) }.exportingCondition { $0.kind == .pdf }
        FileRepresentation(exportedContentType: .png) { try await $0.send(.png) }.exportingCondition { $0.kind == .png }
        FileRepresentation(exportedContentType: .commaSeparatedText) { try await $0.send(.csv) }.exportingCondition { $0.kind == .csv }
    }
}
