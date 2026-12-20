#if !os(tvOS)
import CoreGraphics
@testable import Features
import Testing

@Suite struct WrappedStoryLayoutTests {
    private func fits(_ size: CGSize, desktop: Bool) {
        let layout = WrappedStoryLayout(in: size, desktop: desktop)
        let navigation: CGFloat = layout.sideButtons ? 152 : 0
        #expect(layout.viewport.width + navigation <= size.width + 0.01)
        #expect(layout.viewport.height + layout.hintHeight <= size.height + 0.01)
        #expect(layout.viewport.width <= layout.viewport.height * 0.61)
        #expect(layout.canvas.width >= 371.99)
        #expect(layout.canvas.height >= 679.99)
        #expect(layout.contentTop * layout.scale >= 73.99)
        #expect(abs(layout.canvas.width * layout.scale - layout.viewport.width) < 0.01)
        #expect(abs(layout.canvas.height * layout.scale - layout.viewport.height) < 0.01)
    }

    @Test func sheetStaysInsideShortLaptopWindows() {
        for window in [CGSize(width: 1440, height: 900), CGSize(width: 1280, height: 700),
                       CGSize(width: 850, height: 580), CGSize(width: 510, height: 460)] {
            let sheet = WrappedStoryLayout.sheet(in: window)
            #expect(sheet.width < window.width)
            #expect(sheet.height < window.height)
            fits(sheet, desktop: true)
        }
    }

    @Test func tabletCanRotateAndEnterSplitView() {
        for size in [CGSize(width: 1024, height: 724), CGSize(width: 768, height: 980),
                     CGSize(width: 1366, height: 980), CGSize(width: 1024, height: 1322),
                     CGSize(width: 560, height: 700), CGSize(width: 375, height: 1024),
                     CGSize(width: 320, height: 880)] {
            fits(size, desktop: false)
        }
    }

    @Test func portraitPhoneStillFillsItsSafeAreaAtNativeScale() {
        let size = CGSize(width: 390, height: 763)
        let layout = WrappedStoryLayout(in: size, desktop: false)
        #expect(layout.viewport == size)
        #expect(layout.scale == 1)
        #expect(!layout.sideButtons)
        #expect(layout.radius == 0)
    }

    @Test func firstMeasurementCanBeZero() {
        let layout = WrappedStoryLayout(in: .zero, desktop: false)
        #expect(layout.scale.isFinite && layout.scale > 0)
        #expect(layout.canvas.width.isFinite && layout.canvas.height.isFinite)
    }
}
#endif
