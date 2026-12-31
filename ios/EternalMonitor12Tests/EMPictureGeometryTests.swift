import XCTest
import CoreGraphics
import MetalKit
@testable import EternalMonitor12

final class EMPictureGeometryTests: XCTestCase {
    func testFitContentRectLetterboxesWideVideo() {
        let mapper = ContentRectMapper(viewSize: CGSize(width: 400, height: 300),
                                       videoSize: CGSize(width: 1600, height: 900),
                                       fit: .fit)
        let rect = mapper.contentRect
        XCTAssertEqual(rect.width, 400, accuracy: 0.001)
        XCTAssertEqual(rect.height, 225, accuracy: 0.001)
        XCTAssertEqual(rect.minY, 37.5, accuracy: 0.001)
    }

    func testFillContentRectCoversView() {
        let mapper = ContentRectMapper(viewSize: CGSize(width: 400, height: 300),
                                       videoSize: CGSize(width: 1600, height: 900),
                                       fit: .fill)
        let rect = mapper.contentRect
        XCTAssertEqual(rect.height, 300, accuracy: 0.001)
        // Fill keeps the video aspect ratio and grows past the view width.
        XCTAssertEqual(rect.width, 300 * 1600 / 900, accuracy: 0.01)
        XCTAssertEqual(rect.minX, (400 - 300 * 1600 / 900) / 2, accuracy: 0.01)
        XCTAssertLessThan(rect.minX, 0)
    }

    func testMetalRendererScaleMatchesGeometry() {
        let video = CGSize(width: 1600, height: 900)
        let drawable = CGSize(width: 400, height: 300)
        let fit = MetalRenderer.scale(.fit, video: video, drawable: drawable)
        XCTAssertEqual(fit.x, 1, accuracy: 0.001)
        XCTAssertEqual(fit.y, 0.75, accuracy: 0.001)

        let fill = MetalRenderer.scale(.fill, video: video, drawable: drawable)
        XCTAssertEqual(fill.x, 1600.0 / 900.0 / (400.0 / 300.0), accuracy: 0.001)
        XCTAssertEqual(fill.y, 1, accuracy: 0.001)
    }
}
