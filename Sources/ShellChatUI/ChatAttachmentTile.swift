import SwiftUI

/// A picture or a file in a message. A click opens it; with `remove` it also has a button to take it out again.
public struct ChatAttachmentTile: View {
    private let name: String
    private let picture: Image?
    private let isPicture: Bool
    private let open: () -> Void
    private let remove: (() -> Void)?

    /// `picture` may still be on its way: `isPicture` keeps its place.
    public init(name: String, isPicture: Bool, picture: Image?, open: @escaping () -> Void, remove: (() -> Void)? = nil) {
        self.name = name; self.isPicture = isPicture; self.picture = picture; self.open = open; self.remove = remove
    }

    public var body: some View {
        Button(action: open) {
            if isPicture {
                Color.clear.frame(width: 64, height: 48)
                    .background(.quaternary)
                    .overlay {
                        if let picture { picture.resizable().scaledToFill() } else { Image(systemName: "photo").foregroundStyle(.secondary) }
                    }
                    .clipShape(shape)
                    .overlay { shape.stroke(.quaternary) }
            } else {
                Label { Text(verbatim: name).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "doc.text").foregroundStyle(.secondary) }
                    .font(.callout)
                    .padding(.horizontal, 9).frame(maxWidth: 190).frame(height: remove == nil ? 28 : 48).fixedSize()
                    .background(.quaternary.opacity(0.5), in: shape)
            }
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(isPicture ? Text("Picture \(name)") : Text("File \(name)"))
        .accessibilityHint(Text("Opens it"))
        .overlay(alignment: .topTrailing) {
            if let remove {
                Button("Remove \(name)", systemImage: "xmark.circle.fill", action: remove)
                    .labelStyle(.iconOnly).buttonStyle(.plain).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                    .help("Remove").offset(x: 5, y: -5)
            }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 9) }
}
