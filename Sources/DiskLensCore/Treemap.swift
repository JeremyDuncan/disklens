import CoreGraphics
import Foundation

public struct TreemapCell: Sendable {
    public enum Kind: Sendable {
        case folder      // a container whose contents are drawn on top of it
        case file
        case solidFolder // a folder too small to subdivide
        case remainder   // items of a folder too small to draw one by one
    }
    public let node: NodeID
    public let rect: CGRect
    public let depth: Int
    public let kind: Kind
    public let category: FileCategory
    public let size: Int64
    /// Set only when there is room to draw it.
    public let label: String?
    public let hasHeader: Bool
}

/// Squarified treemap (Bruls, Huizing & van Wijk): block area is proportional to
/// size and blocks stay close to square.
public enum Treemap {
    public static let headerHeight: CGFloat = 18
    private static let minimumArea: CGFloat = 14
    private static let minimumSide: CGFloat = 7

    public static func layout(_ tree: FileTree, root: NodeID, in size: CGSize) -> [TreemapCell] {
        guard size.width > 1, size.height > 1 else { return [] }
        return tree.reading {
            var builder = Builder(tree: tree)
            builder.fill(root, in: CGRect(origin: .zero, size: size), depth: 0)
            return builder.cells
        }
    }

    private struct Builder {
        let tree: FileTree
        var cells: [TreemapCell] = []

        private func liveChildren(_ id: NodeID) -> [NodeID] {
            let node = tree.nodes[Int(id)]
            guard node.childCount > 0 else { return [] }
            return (node.firstChild..<node.firstChild + node.childCount).filter {
                let child = tree.nodes[Int($0)]
                return child.size > 0 && !child.isRemoved
            }
        }

        /// Lays out a folder's children inside `rect`.
        mutating func fill(_ id: NodeID, in rect: CGRect, depth: Int) {
            let children = liveChildren(id)
            let total = children.reduce(Int64(0)) { $0 + tree.nodes[Int($1)].size }
            guard total > 0 else { return }
            let scale = rect.width * rect.height / CGFloat(total)

            var visible = children.filter { CGFloat(tree.nodes[Int($0)].size) * scale >= Treemap.minimumArea }
            visible.sort { tree.nodes[Int($0)].size > tree.nodes[Int($1)].size }
            let shown = visible.reduce(Int64(0)) { $0 + tree.nodes[Int($1)].size }
            var areas = visible.map { CGFloat(tree.nodes[Int($0)].size) * scale }
            let hidden = total - shown
            if hidden > 0 { areas.append(CGFloat(hidden) * scale) }

            for (index, cell) in Treemap.squarify(areas, in: rect).enumerated() {
                if index < visible.count {
                    place(visible[index], in: cell, depth: depth)
                } else if cell.width >= 1, cell.height >= 1 {
                    cells.append(TreemapCell(node: id, rect: cell, depth: depth, kind: .remainder, category: .other,
                                             size: hidden, label: nil, hasHeader: false))
                }
            }
        }

        private mutating func place(_ start: NodeID, in rect: CGRect, depth: Int) {
            var id = start
            var node = tree.nodes[Int(id)]
            guard node.isDirectory else {
                let label = rect.width >= 44 && rect.height >= 18 ? tree.name(of: node) : nil
                cells.append(TreemapCell(node: id, rect: rect, depth: depth, kind: .file, category: node.category,
                                         size: node.size, label: label, hasHeader: false))
                return
            }
            guard min(rect.width, rect.height) >= Treemap.minimumSide, depth < 100 else {
                cells.append(TreemapCell(node: id, rect: rect, depth: depth, kind: .solidFolder,
                                         category: dominantCategory(of: id), size: node.size, label: nil, hasHeader: false))
                return
            }

            // Show a chain of single-child folders as one "a / b / c" block.
            let hasHeader = rect.width >= 60 && rect.height >= 40
            var label = hasHeader ? tree.name(of: node) : nil
            while true {
                let children = liveChildren(id)
                guard children.count == 1, tree.nodes[Int(children[0])].isDirectory else { break }
                id = children[0]
                node = tree.nodes[Int(id)]
                label = label.map { $0 + " / " + tree.name(of: node) }
            }
            // The block stands for the outermost folder, so trashing "Foo.app / Contents" means Foo.app.
            cells.append(TreemapCell(node: start, rect: rect, depth: depth, kind: .folder, category: .other,
                                     size: tree.nodes[Int(start)].size, label: label, hasHeader: hasHeader))
            var inner = rect
            if hasHeader {
                inner = CGRect(x: rect.minX + 3, y: rect.minY + Treemap.headerHeight,
                               width: rect.width - 6, height: rect.height - Treemap.headerHeight - 3)
            } else if min(rect.width, rect.height) > 14 {
                inner = rect.insetBy(dx: 1.5, dy: 1.5)
            }
            fill(id, in: inner, depth: depth + 1)
        }

        /// Follows the largest child down to a file to choose a representative color.
        private func dominantCategory(of id: NodeID) -> FileCategory {
            var current = id
            for _ in 0..<24 {
                let node = tree.nodes[Int(current)]
                if !node.isDirectory { return node.category }
                guard let next = liveChildren(current).max(by: { tree.nodes[Int($0)].size < tree.nodes[Int($1)].size })
                else { break }
                current = next
            }
            return .other
        }
    }

    /// Returns one rectangle per area, in order. Areas should be sorted largest first.
    static func squarify(_ areas: [CGFloat], in rect: CGRect) -> [CGRect] {
        var result: [CGRect] = []
        result.reserveCapacity(areas.count)
        var free = rect
        var index = 0
        while index < areas.count {
            let side = max(min(free.width, free.height), 0.0001)
            var rowSum: CGFloat = 0
            var largest: CGFloat = 0
            var smallest = CGFloat.infinity
            var worst = CGFloat.infinity
            var end = index
            while end < areas.count {
                let area = areas[end]
                let sum = rowSum + area
                let high = max(largest, area), low = max(min(smallest, area), 0.0001)
                let ratio = max(side * side * high / (sum * sum), sum * sum / (side * side * low))
                if ratio > worst { break }
                (rowSum, largest, smallest, worst) = (sum, high, low, ratio)
                end += 1
            }
            if end == index {  // only reachable with degenerate input
                rowSum = areas[index]
                end = index + 1
            }
            let thickness = rowSum / side
            var offset: CGFloat = 0
            let horizontal = free.width >= free.height
            for area in areas[index..<end] {
                let length = rowSum > 0 ? side * area / rowSum : 0
                result.append(horizontal
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                    : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness))
                offset += length
            }
            free = horizontal
                ? CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
                : CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
            index = end
        }
        return result
    }
}
