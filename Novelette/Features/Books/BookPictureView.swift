import SwiftUI
import UIKit

/// A picture on the book's page that was double-tapped or held: a map, a family tree, a plate.
struct BookPicture: Identifiable, Equatable {
    let src: String
    /// The publisher's description of it.
    var alt = ""
    var id: String { src }
}

/// Opens the picture asked for over the reader.
struct BookPictureCover: ViewModifier {
    let model: BookReaderModel?
    let palette: ReaderPalette

    func body(content: Content) -> some View {
        let shown = Binding<BookPicture?>(get: { model?.picture }, set: { model?.picture = $0 })
        content.fullScreenCover(item: shown, onDismiss: { model?.pictureClosed() }) { picture in
            BookPictureView(picture: picture, background: palette.background, load: { src in await model?.pictureImage(src) })
                .readerPanelScheme(palette)
        }
    }
}

/// That picture on the whole screen: pinched or double-tapped to look closer, put away with its
/// button or a swipe down.
struct BookPictureView: View {
    let picture: BookPicture
    let background: UIColor
    let load: (String) async -> UIImage?
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(background).ignoresSafeArea()
                if let image {
                    ZoomableImage(image: image, label: picture.alt.isEmpty ? "Picture" : picture.alt) { dismiss() }
                        .ignoresSafeArea()
                } else if failed {
                    ContentUnavailableView {
                        Label("Couldn't Open the Picture", systemImage: "photo")
                    } actions: {
                        Button("Try Again") { Task { await open() } }
                    }
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ReaderCloseButton { dismiss() }.accessibilityIdentifier("picture.close")
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .task { await open() }
        .closesByEscape()
    }

    private func open() async {
        failed = false
        image = await load(picture.src)
        failed = image == nil
    }
}

/// UIKit's own zooming scroll view, as Photos has it.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let label: String
    let close: () -> Void

    func makeUIView(context: Context) -> ZoomView {
        let view = ZoomView(image: image)
        view.picture.accessibilityLabel = label
        view.close = close
        return view
    }

    func updateUIView(_ view: ZoomView, context: Context) { view.close = close }

    final class ZoomView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let picture: UIImageView
        var close: () -> Void = {}
        private var fitted: CGSize = .zero
        /// The point of the picture in the middle of the screen, in its own points.
        private var middle: CGPoint = .zero

        init(image: UIImage) {
            picture = UIImageView(image: image)
            super.init(frame: .zero)
            delegate = self
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            decelerationRate = .fast
            picture.isAccessibilityElement = true
            picture.accessibilityTraits = .image
            picture.accessibilityIdentifier = "picture.view"
            addSubview(picture)
            contentSize = picture.bounds.size
            let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice(_:)))
            twice.numberOfTapsRequired = 2
            addGestureRecognizer(twice)
            pull.addTarget(self, action: #selector(pulled(_:)))
            pull.delegate = self
            // Two fingers are a pinch.
            pull.maximumNumberOfTouches = 1
            addGestureRecognizer(pull)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            fit()
            centre()
        }

        /// The whole picture on the screen, again when the screen turns; looked at closely, the same part of it as closely.
        private func fit() {
            let size = picture.image?.size ?? .zero
            guard bounds.size != fitted, bounds.width > 0, bounds.height > 0, size.width > 0, size.height > 0 else { return }
            let close = fitted != .zero && !isWhole
            let zoom = PictureZoom.on(bounds.size, picture: size, looking: close ? (zoomScale, middle) : nil)
            minimumZoomScale = zoom.least
            maximumZoomScale = zoom.most
            zoomScale = zoom.scale
            centre()
            contentOffset = zoom.offset
            fitted = bounds.size
            noteMiddle()
        }

        private func noteMiddle() {
            // While the screen turns the offset is still the old one's.
            guard bounds.size == fitted, zoomScale > 0 else { return }
            middle = CGPoint(x: bounds.midX / zoomScale, y: bounds.midY / zoomScale)
        }

        private func centre() {
            let x = PictureZoom.room(contentSize.width, in: bounds.width), y = PictureZoom.room(contentSize.height, in: bounds.height)
            let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != inset { contentInset = inset }
        }

        private var isWhole: Bool { zoomScale <= minimumZoomScale * 1.01 }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centre(); noteMiddle() }
        func scrollViewDidScroll(_ scrollView: UIScrollView) { noteMiddle() }

        @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
            guard isWhole else { setZoomScale(minimumZoomScale, animated: true); return }
            let scale = min(minimumZoomScale * 2.5, maximumZoomScale), point = tap.location(in: picture)
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }

        /// Beside the scrolling, which has nothing to do while the whole picture shows.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            g === pull
        }

        private let pull = UIPanGestureRecognizer()

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pull else { return super.gestureRecognizerShouldBegin(g) }
            let speed = pull.velocity(in: self)
            return isWhole && PageClose.isDown(dx: speed.x, dy: speed.y)
        }

        /// The whole picture goes with the finger, as in Photos; let go of early it comes back.
        @objc private func pulled(_ g: UIPanGestureRecognizer) {
            let moved = g.translation(in: superview)
            switch g.state {
            case .changed:
                transform = CGAffineTransform(translationX: moved.x, y: max(0, moved.y))
            case .ended where PageClose.commits(dy: moved.y, velocity: g.velocity(in: superview).y):
                close()
            case .ended, .cancelled, .failed:
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) { self.transform = .identity }
            default: break
            }
        }
    }
}
