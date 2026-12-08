import AppKit

/// The columns open as the Music app's song list: a favorite star in the
/// gutter, Song (title over "Album — Artist"), Time and a "…" button. The
/// rest can be turned on from the header's menu.
struct TrackColumn {
    let id: String
    let title: String
    /// Nil for a column that does not sort (the "…" button).
    let field: TrackSortField?
    let minWidth: CGFloat
    var width: CGFloat?
    var maxWidth: CGFloat?
    let isVisibleByDefault: Bool

    /// Always shown and left out of the header's column menu.
    static let fixedIDs: Set<String> = ["title", "more"]

    static let all: [TrackColumn] = [
        TrackColumn(id: "trackNumber", title: "#", field: .trackNumber, minWidth: 20, width: 28, maxWidth: 44, isVisibleByDefault: false),
        TrackColumn(id: "favorite", title: "", field: .favorite, minWidth: 37, width: 37, maxWidth: 37, isVisibleByDefault: true),
        TrackColumn(id: "discNumber", title: String(localized: "Disc"), field: .discNumber, minWidth: 20, isVisibleByDefault: false),
        TrackColumn(id: "title", title: String(localized: "Song"), field: .title, minWidth: 200, width: 600, isVisibleByDefault: true),
        TrackColumn(id: "artist", title: String(localized: "Artist"), field: .artist, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(id: "album", title: String(localized: "Album"), field: .album, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(id: "genre", title: String(localized: "Genre"), field: .genre, minWidth: 80, isVisibleByDefault: false),
        TrackColumn(id: "year", title: String(localized: "Year"), field: .year, minWidth: 40, isVisibleByDefault: false),
        TrackColumn(id: "composer", title: String(localized: "Composer"), field: .composer, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(id: "filename", title: String(localized: "Filename"), field: .filename, minWidth: 200, isVisibleByDefault: false),
        TrackColumn(id: "dateAdded", title: String(localized: "Date Added"), field: .dateAdded, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(
            id: "duration",
            title: String(localized: "Time"),
            field: .duration,
            minWidth: 56,
            width: 56,
            maxWidth: 56,
            isVisibleByDefault: true
        ),
        // The "…" and the page's right margin after it.
        TrackColumn(id: "more", title: "", field: nil, minWidth: 85, width: 85, maxWidth: 85, isVisibleByDefault: true)
    ]

    func makeTableColumn(sortable: Bool) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        let headerCell = TrackHeaderCell(textCell: title)
        headerCell.drawsLeadingDivider = id == "duration"
        column.headerCell = headerCell
        column.title = title
        column.minWidth = minWidth
        column.width = width ?? minWidth * 1.5
        if let maxWidth { column.maxWidth = maxWidth }
        if let maxWidth, maxWidth <= column.width { column.resizingMask = [] }
        if id == "duration" { column.headerCell.alignment = .right }
        if sortable, let field {
            column.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: true)
        }
        return column
    }

    private static let visibleKey = "trackTableSongColumns"

    static func storedVisibleIDs() -> [String] {
        let stored = UserDefaults.standard.stringArray(forKey: visibleKey) ?? all.filter(\.isVisibleByDefault).map(\.id)
        return stored + fixedIDs
    }

    static func storeVisibleIDs(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: visibleKey)
    }
}

final class TrackNSTableView: NSTableView {
    var onReturn: (() -> Void)?

    private var fittedWidth: CGFloat = 0

    override func layout() {
        super.layout()
        guard let width = enclosingScrollView?.contentView.bounds.width, width > 0, width != fittedWidth else { return }
        fittedWidth = width
        fitColumns(to: width)
    }

    /// Song takes whatever the other visible columns leave, as in the Music
    /// app, so the "…" column never falls off the right edge.
    func fitColumns(to width: CGFloat) {
        let visible = tableColumns.filter { !$0.isHidden }
        guard let title = visible.first(where: { $0.identifier.rawValue == "title" }) else { return }
        let spacing = intercellSpacing.width * CGFloat(visible.count)
        let others = visible.filter { $0 !== title }.reduce(0) { $0 + $1.width }
        title.width = max(title.minWidth, width - spacing - others)
    }

    override func drawGrid(inClipRect clipRect: NSRect) {}

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let link = responder as? LinkCellView, let event, event.type == .leftMouseDown {
            return link.isOverText(event)
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

extension NSTableView {
    func reusableCell<Cell: NSTableCellView>(_ type: Cell.Type, id: String) -> Cell {
        let identifier = NSUserInterfaceItemIdentifier(id)
        if let cell = makeView(withIdentifier: identifier, owner: nil) as? Cell {
            return cell
        }
        let cell = Cell()
        cell.identifier = identifier
        return cell
    }
}

extension NSImage {
    /// Configured symbols are looked up once: resolving one per cell shows up when a list opens.
    @MainActor private static var symbols: [String: NSImage] = [:]

    @MainActor
    static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        let key = "\(name)-\(size)"
        if let image = symbols[key] { return image }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        symbols[key] = image
        return image
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, action handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @MainActor
    @objc
    private func run() {
        handler()
    }
}
