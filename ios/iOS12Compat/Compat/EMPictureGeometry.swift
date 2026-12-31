import CoreGraphics
import Foundation

/// How the PC picture sits on the iPad screen. Fit shows the whole picture,
/// with bars when the shapes differ; Fill scales it up evenly until it
/// covers the screen and trims the edges that don't fit. Never stretches.
///
/// This is the same pure geometry as Input/TouchRelay.swift, kept here so the
/// iOS 12 target can render without pulling in TouchRelayMachine (which
/// references the iOS 17 Haptics implementation).
enum PictureFit: String {
    case fit
    case fill
}

/// Maps view-space points onto the displayed video's content rect.
/// Mirrors MetalRenderer.aspectFitScale / aspectFillScale.
struct ContentRectMapper {
    var viewSize: CGSize
    var videoSize: CGSize
    var fit: PictureFit = .fit

    /// The rectangle (in view coordinates) the whole video occupies. In Fill
    /// it is larger than the view and its edges lie off screen.
    var contentRect: CGRect {
        guard viewSize.width > 0, viewSize.height > 0,
              videoSize.width > 0, videoSize.height > 0 else { return .zero }
        let videoAspect = videoSize.width / videoSize.height
        let viewAspect = viewSize.width / viewSize.height
        let fullWidth = fit == .fill ? videoAspect <= viewAspect : videoAspect > viewAspect
        if fullWidth {
            let height = viewSize.width / videoAspect
            return CGRect(x: 0, y: (viewSize.height - height) / 2, width: viewSize.width, height: height)
        } else {
            let width = viewSize.height * videoAspect
            return CGRect(x: (viewSize.width - width) / 2, y: 0, width: width, height: viewSize.height)
        }
    }
}
