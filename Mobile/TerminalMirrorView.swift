import SwiftUI
import SwiftTerm
import UIKit

/// A live copy of an agent's terminal on the Mac, drawn by SwiftTerm at the Mac terminal's exact size (so Claude's
/// layout, suggestions and menus look the same). It opens at a readable size (drag sideways for long lines); pinch to
/// zoom, and the zoom is remembered.
/// Tap it to type: keys (with Esc, Ctrl, Tab and arrows from the bar above the keyboard) go to the Mac terminal.
struct TerminalMirrorView: UIViewRepresentable {
    @Environment(RemoteClient.self) private var client
    @Environment(\.themePalette) private var palette
    let agentID: UUID

    func makeUIView(context: Context) -> MirrorScrollView {
        let view = MirrorScrollView()
        view.apply(palette)
        let client = client
        let id = agentID
        view.onInput = { [weak client] data in client?.sendInput(data, to: id) }
        client.terminalSink = { [weak view] message in view?.handle(message) }
        return view
    }

    func updateUIView(_ view: MirrorScrollView, context: Context) {
        view.apply(palette)
    }
}

/// Zooms and pans the terminal view, which keeps the Mac's columns and rows whatever the zoom.
final class MirrorScrollView: UIScrollView, UIScrollViewDelegate, TerminalViewDelegate {
    let terminalView: TerminalView
    var onInput: ((Data) -> Void)?

    private static let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var fix = ScrollDownFix()
    private var hasScreen = false
    /// The zoom the user last pinched to (1 = 13pt text). Starts at about 9.5pt, readable on a phone.
    private static let zoomKey = "mirror.zoom"
    private var preferredZoom: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: zoomKey)
        return saved > 0 ? CGFloat(saved) : 0.73
    }()
    private var lastSize: CGSize = .zero
    private var palette: ThemePalette?

    init() {
        terminalView = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), font: Self.font)
        super.init(frame: .zero)
        delegate = self
        addSubview(terminalView)
        terminalView.terminalDelegate = self
        // Taps focus the keyboard; they aren't clicks for Claude.
        terminalView.allowMouseReporting = false
        terminalView.isHidden = true
        minimumZoomScale = 0.2
        maximumZoomScale = 1.6
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        keyboardDismissMode = .interactive
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(_ palette: ThemePalette) {
        guard self.palette != palette else { return }
        self.palette = palette
        let bg = UIColor(Theme.pane.color(in: palette, dark: true))
        backgroundColor = bg
        terminalView.nativeBackgroundColor = bg
        terminalView.nativeForegroundColor = UIColor(Theme.fg.color(in: palette, dark: true))
        terminalView.caretColor = UIColor(Theme.accent.color(in: palette, dark: true))
    }

    // MARK: Messages from the Mac

    func handle(_ message: RemoteMessage) {
        switch message {
        case .screen(_, let cols, let rows, let data):
            setShape(cols: cols, rows: rows)
            fix = ScrollDownFix()
            terminalView.getTerminal().resetToInitialState()
            feed(data)
            terminalView.isHidden = false
            hasScreen = true
            scrollToBottom()
            setContentOffset(CGPoint(x: -contentInset.left, y: contentOffset.y), animated: false)   // the prompt starts at the left
        case .output(_, let data):
            guard hasScreen else { return }
            feed(data)
        default:
            break
        }
    }

    private func feed(_ data: Data) {
        for piece in fix.split(ArraySlice(data)) {
            switch piece {
            case .bytes(let bytes):
                terminalView.feed(byteArray: bytes)
            case .resetMargins:
                let terminal = terminalView.getTerminal()
                terminal.buffer.marginLeft = 0
                terminal.buffer.marginRight = terminal.cols - 1
            }
        }
    }

    // MARK: Size and zoom

    /// The frame that gives SwiftTerm exactly `cols` × `rows` cells (it divides the bounds by the cell size).
    private func setShape(cols: Int, rows: Int) {
        let font = Self.font
        let cellWidth = "W".size(withAttributes: [.font: font]).width
        let cellHeight = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        let size = CGSize(width: CGFloat(cols) * cellWidth + cellWidth / 2,
                          height: CGFloat(rows) * cellHeight + cellHeight / 2)
        guard terminalView.bounds.size != size else { return }
        let scale = zoomScale
        zoomScale = 1
        terminalView.frame = CGRect(origin: .zero, size: size)
        terminalView.layoutIfNeeded()
        contentSize = size
        zoomScale = scale
        applyZoom()
    }

    /// The preferred zoom, but never smaller than fitting the whole width (pinching out all the way shows it all).
    private func applyZoom() {
        let width = terminalView.bounds.width
        guard width > 0, bounds.width > 0 else { return }
        minimumZoomScale = min(bounds.width / width, 1)
        zoomScale = min(max(preferredZoom, minimumZoomScale), maximumZoomScale)
    }

    private func scrollToBottom() {
        anchorBottom()
        let y = max(contentSize.height - bounds.height, -contentInset.top)
        setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: false)
    }

    /// A terminal shorter than the view sits at the bottom, by the prompt, like a terminal window. One narrower than
    /// the view (an iPad column) sits in the middle.
    private func anchorBottom() {
        let top = max(bounds.height - contentSize.height, 0)
        if contentInset.top != top { contentInset.top = top }
        let side = max((bounds.width - contentSize.width) / 2, 0).rounded(.down)
        if contentInset.left != side {
            contentInset.left = side
            contentInset.right = side
            if side > 0 { contentOffset.x = -side }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        applyZoom()
        scrollToBottom()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { terminalView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { anchorBottom() }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        preferredZoom = scale
        UserDefaults.standard.set(Double(scale), forKey: Self.zoomKey)
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) { onInput?(Data(data)) }
    /// The size comes from the Mac; the phone never resizes the Mac terminal.
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            UIApplication.shared.open(url)
        }
    }
    func bell(source: TerminalView) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
