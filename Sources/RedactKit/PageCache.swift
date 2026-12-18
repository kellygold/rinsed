import Foundation
import PDFKit
import CoreGraphics

/// Pictures of a document's pages for the screen, drawn when asked for and kept only while recently used.
/// A long document never holds more than `budget` bytes of page pictures, however many pages it has; a page that
/// scrolls back into view after being dropped is simply drawn again. It reads the file through its own PDF handle and
/// one queue, so drawing for the screen never overlaps the reading pass on the same PDFKit objects.
public final class PageCache: @unchecked Sendable {
    private let data: Data
    private let scale: CGFloat
    public let budget: Int
    private let queue = DispatchQueue(label: "app.rinsed.pages", qos: .userInitiated)
    private var doc: PDFDocument?
    private var kept: [Int: CGImage] = [:]
    private var order: [Int] = []           // least recently used first

    /// `data`: the file's bytes as opened. The cache never goes back to the file on disk, which may have changed.
    public init(data: Data, scale: CGFloat = 2, budget: Int = 160 << 20) { self.data = data; self.scale = scale; self.budget = budget }
    public convenience init(url: URL, scale: CGFloat = 2, budget: Int = 160 << 20) { self.init(data: (try? Data(contentsOf: url)) ?? Data(), scale: scale, budget: budget) }

    /// Bytes of page pictures held now, and which pages they are. For tests and diagnostics.
    public var held: (bytes: Int, pages: [Int]) { queue.sync { (kept.values.reduce(0) { $0 + $1.bytesPerRow * $1.height }, order) } }

    public func image(_ index: Int) async -> CGImage? {
        await withCheckedContinuation { done in queue.async { done.resume(returning: self.load(index)) } }
    }

    /// A small picture of one page (for the document list). Not kept here: the caller keeps the one it needs.
    public func thumbnail(_ index: Int, width: CGFloat = 120) async -> CGImage? {
        await withCheckedContinuation { done in
            queue.async {
                guard let page = self.page(index) else { return done.resume(returning: nil) }
                done.resume(returning: Engine.render(page, scale: width / max(Engine.Geometry(page).size.width, 1)))
            }
        }
    }

    private func open() -> PDFDocument? { if doc == nil { doc = PDFDocument(data: data) }; return doc }
    /// PDFKit raises an exception for a page number past the end, so that is checked here.
    private func page(_ index: Int) -> PDFPage? { guard let d = open(), index >= 0, index < d.pageCount else { return nil }; return d.page(at: index) }

    private func load(_ index: Int) -> CGImage? {
        if let img = kept[index] { order.removeAll { $0 == index }; order.append(index); return img }
        guard let page = page(index), let img = Engine.render(page, scale: scale) else { return nil }
        kept[index] = img; order.append(index)
        var bytes = kept.values.reduce(0) { $0 + $1.bytesPerRow * $1.height }
        while bytes > budget, order.count > 1 {             // always keep the page just asked for
            let old = order.removeFirst()
            if let gone = kept.removeValue(forKey: old) { bytes -= gone.bytesPerRow * gone.height }
        }
        return img
    }
}
