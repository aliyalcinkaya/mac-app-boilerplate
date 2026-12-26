import Foundation
import ShellCore

/// Made-up records for the preview build, so every page has something to show. Dates count back from now.
public enum SampleData {
    /// Only into an app that has nothing yet.
    public static func fill(_ records: Records, _ warehouse: any Warehouse, now: Date = .now) async throws {
        guard try records.all(Project.self).isEmpty, try records.all(Note.self).isEmpty else { return }
        for project in projects(now) { try records.save(project) }
        for note in notes(now) { try records.save(note) }
        if try await warehouse.tables().isEmpty { _ = try await warehouse.importRows(orders(now), table: "orders") }
    }

    private static func ago(_ days: Double, _ now: Date) -> Date { now.addingTimeInterval(-days * 86_400) }

    static func projects(_ now: Date) -> [Project] {
        func project(_ title: String, _ status: Project.Status, due: Double?, created: Double, _ notes: String) -> Project {
            Project(title: title, notes: notes, status: status, due: due.map { ago(-$0, now).day }, createdAt: ago(created, now))
        }
        return [
            project("Website refresh", .active, due: 21, created: 2, "New home page first, then the pricing page.\n\nAsk for two photos of the workshop."),
            project("Spring catalog", .waiting, due: 5, created: 9, "The printer needs the final page count."),
            project("Customer survey", .active, due: 34, created: 16, "Ten questions at most. Send it to people who ordered twice."),
            project("Move to the new office", .active, due: nil, created: 24, "Internet, keys, signs."),
            project("Stock count", .done, due: -12, created: 33, "Two shelves were off by one box."),
            project("Year-end report", .done, due: -30, created: 41, "Sent and filed."),
        ]
    }

    static func notes(_ now: Date) -> [Note] {
        [
            Note(text: "# Meeting with the printer\n\n- Paper: **matte**, 120 g\n- Price holds until the end of the month\n- They want the files as PDF", createdAt: ago(1, now)),
            Note(text: "# Ideas for the home page\n\nOne sentence on what we do, then *three* pictures.\n\n1. Workshop\n2. Team\n3. Finished work", createdAt: ago(8, now)),
            Note(text: "# Questions for the survey\n\n| Question | Answer |\n|---|---|\n| How did you find us? | One of five |\n| What almost stopped you from ordering? | Open |\n\n- [x] Ask the team\n- [ ] Send a test", createdAt: ago(15, now)),
            Note(text: "Office key code is with the front desk", createdAt: ago(23, now)),
        ]
    }

    static func orders(_ now: Date) -> [[String: JSONValue]] {
        let channels = ["Shop", "Website", "Phone"], products = ["Lamp", "Shelf", "Chair", "Table"]
        return (0..<480).map { i in
            ["order_id": .number(Double(1000 + i)), "ordered_on": .string(ago(Double(i) * 0.75, now).day), "channel": .string(channels[i * 7 % 10 / 4]),
             "product": .string(products[i * 13 % 11 % 4]), "amount": .number(Double(40 + i * 37 % 260))]
        }
    }
}
