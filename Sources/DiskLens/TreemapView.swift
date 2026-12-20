import DiskLensCore
import SwiftUI

struct TreemapView: View {
    @Environment(AppModel.self) private var model
    @State private var hovered: TreemapCell?
    @State private var pointer = CGPoint.zero
    /// Outlives the hover, because opening a context menu ends it.
    @State private var contextNode: NodeID?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                TreemapCanvas(cells: model.cells, highlight: model.highlight)
                if let hovered { HoverOutline(rect: hovered.rect) }
                SelectionLayer(cells: model.cells)
                if let hovered { tooltip(for: hovered, in: geometry.size) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    pointer = point
                    hovered = cell(at: point)
                    contextNode = hovered?.node
                case .ended:
                    hovered = nil
                }
            }
            .gesture(SpatialTapGesture(count: 2).onEnded { tap in
                if let cell = cell(at: tap.location) { model.zoom(to: cell.node) }
            })
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                // Leave the search field, so that Space previews instead of typing.
                NSApp.keyWindow?.makeFirstResponder(nil)
                guard let node = cell(at: tap.location)?.node else { return model.select(nil) }
                // ⌘-click or ⇧-click builds up a selection.
                if NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) { model.select(node) } else { model.toggle(node) }
            })
            .contextMenu {
                if let node = contextNode { ItemMenu(node: node) }
            }
            .onChange(of: geometry.size, initial: true) { _, size in model.setCanvasSize(size) }
        }
        .background(Theme.surface)
        .clipped()
        .accessibilityLabel("Treemap of \(model.focusEntry?.name ?? "scan"). The Contents list shows the same data.")
    }

    /// Cells are stored parents first, so the last match is the innermost.
    private func cell(at point: CGPoint) -> TreemapCell? {
        model.cells.last { $0.rect.contains(point) }
    }

    private func tooltip(for cell: TreemapCell, in size: CGSize) -> some View {
        let entry = model.tree?.entry(cell.node)
        let width: CGFloat = 260
        return VStack(alignment: .leading, spacing: 3) {
            Text(cell.kind == .remainder ? "Smaller items in \(entry?.name ?? "")" : entry?.name ?? "")
                .font(.callout.weight(.semibold)).lineLimit(2).truncationMode(.middle)
            HStack(spacing: 6) {
                Text(formatBytes(cell.size)).monospacedDigit()
                Text(formatShare(cell.size, of: model.focusEntry?.size ?? 0)).foregroundStyle(.secondary)
            }
            switch cell.kind {
            case .file:
                Label { Text(cell.category.title) } icon: { Swatch(category: cell.category) }
            case .folder, .solidFolder:
                Text(formatFiles(entry?.fileCount ?? 0)).foregroundStyle(.secondary)
            case .remainder:
                EmptyView()
            }
        }
        .font(.caption)
        .padding(10)
        .frame(width: width, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .offset(x: pointer.x + 18 + width > size.width ? max(0, pointer.x - width - 12) : pointer.x + 18,
                y: pointer.y + 100 > size.height ? max(0, pointer.y - 90) : pointer.y + 18)
        .allowsHitTesting(false)
    }
}

private struct HoverOutline: View {
    let rect: CGRect
    var body: some View {
        RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.primaryInk.opacity(0.7), lineWidth: 1.5)
            .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
    }
}

/// Outlines what is selected and puts a trash button on the block clicked last.
private struct SelectionLayer: View {
    @Environment(AppModel.self) private var model
    let cells: [TreemapCell]

    var body: some View {
        if !model.selectedItems.isEmpty {
            let drawn = Dictionary(cells.lazy.filter { $0.kind != .remainder }.map { ($0.node, $0.rect) }, uniquingKeysWith: { a, _ in a })
            let exact = model.selectedItems.compactMap { drawn[$0.id] }
            // An item too small to draw is shown by the nearest folder around it, with a dashed line.
            let enclosing = exact.isEmpty ? model.selectionLineage.lazy.compactMap { drawn[$0] }.first : nil
            Canvas { context, _ in
                for rect in exact {
                    let path = Path(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 3)
                    context.fill(path, with: .color(Theme.surface.opacity(0.35)))
                    context.stroke(path, with: .color(Theme.surface), lineWidth: 5)
                    context.stroke(path, with: .color(Theme.primaryInk), lineWidth: 2.5)
                }
                if let enclosing {
                    context.stroke(Path(roundedRect: enclosing.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 3),
                                   with: .color(Theme.primaryInk), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
            }
            .allowsHitTesting(false)

            if let id = model.selectionLineage.last(where: model.selectedIDs.contains), id != FileTree.root, let rect = drawn[id], rect.width > 34, rect.height > 30 {
                Button { model.requestTrash() } label: {
                    Image(systemName: "trash.fill").font(.system(size: 11)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(.red, in: Circle())
                }
                .buttonStyle(.plain)
                .help(model.selectedItems.count > 1 ? "Move \(model.selectedItems.count) items to Trash" : "Move to Trash")
                .accessibilityLabel("Move selection to Trash")
                .offset(x: rect.maxX - 29, y: rect.minY + 5)
            }
        }
    }
}

/// Separate from the hover layer so moving the pointer never redraws the blocks.
private struct TreemapCanvas: View {
    let cells: [TreemapCell]
    let highlight: FileCategory?

    var body: some View {
        Canvas { context, _ in
            var fills: [FileCategory: Path] = [:]
            var remainder = Path()
            for cell in cells {
                let side = min(cell.rect.width, cell.rect.height)
                let rect = cell.rect.insetBy(dx: side > 8 ? 1 : 0.4, dy: side > 8 ? 1 : 0.4)
                switch cell.kind {
                case .folder:
                    // Containers sit beneath every leaf and go from outer to inner.
                    context.fill(Path(roundedRect: rect, cornerRadius: side > 30 ? 4 : 1),
                                 with: .color(cell.depth.isMultiple(of: 2) ? Theme.folderEven : Theme.folderOdd))
                case .file, .solidFolder:
                    if side > 14 {
                        fills[cell.category, default: Path()].addRoundedRect(in: rect, cornerSize: CGSize(width: 3, height: 3))
                    } else {
                        fills[cell.category, default: Path()].addRect(rect)
                    }
                case .remainder:
                    remainder.addRect(rect)
                }
            }
            context.fill(remainder, with: .color(Theme.remainder))
            for (category, path) in fills {
                context.fill(path, with: .color(Theme.color(category).opacity(highlight == nil || highlight == category ? 1 : 0.15)))
            }
            for cell in cells {
                guard let label = cell.label else { continue }
                if cell.kind == .folder {
                    draw(label, size: cell.size, in: CGRect(x: cell.rect.minX + 6, y: cell.rect.minY + 2,
                                                            width: cell.rect.width - 12, height: Treemap.headerHeight - 3),
                         color: Theme.primaryInk, weight: .semibold, inline: true, context: context)
                } else {
                    let dimmed = highlight != nil && highlight != cell.category
                    draw(label, size: cell.size, in: cell.rect.insetBy(dx: 5, dy: 3),
                         color: dimmed ? Theme.primaryInk.opacity(0.5) : Theme.ink(on: cell.category),
                         weight: .medium, inline: false, context: context)
                }
            }
        }
    }

    private func draw(_ label: String, size: Int64, in rect: CGRect, color: Color, weight: Font.Weight,
                      inline: Bool, context: GraphicsContext) {
        var context = context
        context.clip(to: Path(rect))
        let font = Font.system(size: 11, weight: weight)
        let detail = context.resolve(Text(formatBytes(size)).font(.system(size: 10)).foregroundStyle(color.opacity(0.85)))
        let detailSize = detail.measure(in: rect.size)
        var textRect = rect
        if inline {
            if rect.width > detailSize.width + 70 {
                context.draw(detail, at: CGPoint(x: rect.maxX, y: rect.minY + 1), anchor: .topTrailing)
                textRect.size.width -= detailSize.width + 8
            }
        } else if rect.height > 30 {
            context.draw(detail, at: CGPoint(x: rect.minX, y: rect.minY + 15), anchor: .topLeading)
        }
        context.draw(context.resolve(Text(fit(label, width: textRect.width, keepEnd: !inline)).font(font).foregroundStyle(color)),
                     at: textRect.origin, anchor: .topLeading)
    }

    /// Cheap truncation; measuring thousands of strings would be slow. File names
    /// keep their end, where the extension is.
    private func fit(_ label: String, width: CGFloat, keepEnd: Bool) -> String {
        let limit = max(3, Int(width / 6.6))
        guard label.count > limit else { return label }
        let tail = keepEnd ? min(6, limit / 3) : 0
        return label.prefix(limit - tail - 1) + "…" + label.suffix(tail)
    }
}

struct Swatch: View {
    let category: FileCategory
    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(Theme.color(category)).frame(width: 10, height: 10)
    }
}

struct ItemMenu: View {
    @Environment(AppModel.self) private var model
    let node: NodeID

    var body: some View {
        Button("Zoom In") { model.zoom(to: node) }
        Divider()
        Button("Quick Look") { model.select(node); model.toggleQuickLook() }
        Button("Reveal in Finder") { model.select(node); model.revealInFinder() }
        Button("Copy Path") { model.select(node); model.copyPath() }
        Divider()
        Button(model.selectedIDs.contains(node) ? "Remove from Selection" : "Add to Selection") { model.toggle(node) }
        Button(model.selectedIDs.contains(node) && model.selectedItems.count > 1
               ? "Move \(model.selectedItems.count.formatted()) Items to Trash…" : "Move to Trash…", role: .destructive) {
            model.requestTrash(including: node)
        }
    }
}
