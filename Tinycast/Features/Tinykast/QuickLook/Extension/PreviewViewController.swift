import AppKit
import QuickLookUI

/// Finder's Space preview of a Markdown or text file; it reads the file and never writes.
final class PreviewViewController: NSViewController, QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let content = await QuickLookPreviewReader.read(url)
        let preview = QuickLookPreviewView(content)
        preview.frame = view.bounds
        preview.autoresizingMask = [.width, .height]
        view.addSubview(preview)
    }
}
