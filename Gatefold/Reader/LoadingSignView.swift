import GatefoldCore
import UIKit

/// The loading sign over the page: a spinner in the reader's ink and, under it, where he's going ("Chapter XXXVIII"),
/// in the reader's font. At phone width the system's small grey spinner alone on a white page read as a blank page,
/// and it can stay up for as long as a reload's 30 s (main run 46632243878, gatefold#847). Calm: no progress, no
/// "please wait".
final class LoadingSignView: UIView {
    private let spinner = UIActivityIndicatorView(style: .large)
    private let line = UILabel()
    /// Between the spinner and the line.
    private static let gap: CGFloat = 14

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "reader.loadingSign"
        spinner.hidesWhenStopped = false
        line.numberOfLines = 2
        line.textAlignment = .center
        line.lineBreakMode = .byTruncatingTail
        addSubview(spinner)
        addSubview(line)
        show(destination: nil, ink: .label, font: .original)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var isAnimating: Bool { spinner.isAnimating }
    func startAnimating() { spinner.startAnimating() }
    func stopAnimating() { spinner.stopAnimating() }

    /// The line names `destination`; none, the spinner alone.
    func show(destination: String?, ink: UIColor, font: ReaderFont) {
        spinner.color = ink
        line.textColor = ink
        line.font = Self.lineFont(font)
        line.text = destination
        line.isHidden = destination == nil
        accessibilityLabel = destination.map { String(localized: "Loading \($0)") } ?? String(localized: "Loading the page")
    }

    /// The spinner centred on `point`, where the sign has always stood, with the line under it, no wider than `width`
    /// allows.
    func place(centeredOn point: CGPoint, within width: CGFloat) {
        let w = max(120, min(width - 48, 320))
        let spin = spinner.intrinsicContentSize
        let text = line.isHidden ? .zero : line.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
        let gap = line.isHidden ? 0 : Self.gap
        frame = CGRect(x: point.x - w / 2, y: point.y - spin.height / 2, width: w, height: spin.height + gap + ceil(text.height))
        spinner.frame = CGRect(x: (w - spin.width) / 2, y: 0, width: spin.width, height: spin.height)
        line.frame = CGRect(x: 0, y: spin.height + gap, width: w, height: ceil(text.height))
    }

    /// The reader's face at body size, scaled with his text size setting.
    static func lineFont(_ font: ReaderFont) -> UIFont {
        let size: CGFloat = 17
        let base: UIFont
        switch font {
        case .original, .newYork:
            let system = UIFont.systemFont(ofSize: size)
            base = system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system
        case .iowan: base = UIFont(name: "Iowan Old Style", size: size) ?? .systemFont(ofSize: size)
        case .georgia: base = UIFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
        case .system: base = .systemFont(ofSize: size)
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }
}
