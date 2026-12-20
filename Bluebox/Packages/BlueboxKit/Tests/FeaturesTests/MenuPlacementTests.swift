import CoreGraphics
@testable import DesignSystem
import Foundation
import SwiftUI
import Testing

/// Bluebox menus open under or over their button and never leave the safe
/// area, wherever the button is: high up, low down, at a side, or scrolled away.
@Suite struct MenuPlacementTests {
    // An iPhone-sized safe area: below the status bar, above the home indicator.
    let phone = CGRect(x: 0, y: 59, width: 393, height: 852 - 59 - 34)
    let menu = CGSize(width: 300, height: 360)
    let m = BlueboxMenuPlacement.margin, g = BlueboxMenuPlacement.gap

    private func inside(_ frame: CGRect, _ area: CGRect) -> Bool {
        area.insetBy(dx: m, dy: m).contains(frame) || area.insetBy(dx: m, dy: m) == frame
    }

    @Test func growsFromTheTriggerInWindowCoordinates() {
        let window = CGRect(x: 100, y: 40, width: 800, height: 600)
        let button = CGRect(x: 680, y: 170, width: 40, height: 40)
        #expect(BlueboxMenuPlacement.pivot(anchor: button, in: window) == UnitPoint(x: 0.75, y: 0.25))
        let gone = button.offsetBy(dx: 400, dy: -250)
        #expect(BlueboxMenuPlacement.pivot(anchor: gone, in: window) == .topTrailing)
        #expect(BlueboxMenuPlacement.pivot(anchor: button, in: .zero) == .center)
    }

    @MainActor @Test func onlyBackReturnsFocusToTheActiveTrigger() {
        let presenter = BlueboxMenuPresenter()
        let first = UUID(), more = UUID()
        var requests: [Bool] = []
        @MainActor func open(_ id: UUID) {
            presenter.present(.init(id: id, anchor: .zero, title: "More", content: { [] }) {
                requests.append($0)
            })
        }

        open(first)
        open(more)
        let scrolled = CGRect(x: 320, y: 240, width: 44, height: 44)
        presenter.move(more, to: scrolled)
        presenter.dismiss(first, returnFocus: true)  // the outgoing panel
        #expect(presenter.active?.anchor == scrolled)
        #expect(requests == [false])
        presenter.dismiss(more, returnFocus: true)
        #expect(presenter.active == nil)
        open(more)
        presenter.dismiss(more)  // picking an action must leave focus free for the next page
        #expect(requests == [false, true, false])
    }

    @Test func opensBelowAButtonHighUp() {
        let button = CGRect(x: 20, y: 70, width: 40, height: 40)
        let f = BlueboxMenuPlacement.frame(anchor: button, natural: menu, in: phone)
        #expect(f.minY == button.maxY + g)
        #expect(f.minX == button.minX)
        #expect(f.size == menu)
        #expect(inside(f, phone))
    }

    @Test func opensAboveAButtonLowDown() {
        let button = CGRect(x: 20, y: 760, width: 40, height: 40)
        let f = BlueboxMenuPlacement.frame(anchor: button, natural: menu, in: phone)
        #expect(f.maxY == button.minY - g)
        #expect(inside(f, phone))
    }

    @Test func linesUpWithTheTrailingEdgeOnTheRightAndStaysOnScreen() {
        let button = CGRect(x: 350, y: 100, width: 40, height: 40)
        let f = BlueboxMenuPlacement.frame(anchor: button, natural: menu, in: phone)
        #expect(f.maxX <= phone.maxX - m)
        #expect(inside(f, phone))
        let leftEdge = CGRect(x: -30, y: 100, width: 40, height: 40)  // a poster half off the left
        #expect(inside(BlueboxMenuPlacement.frame(anchor: leftEdge, natural: menu, in: phone), phone))
    }

    @Test func aButtonUnderTheStatusBarStillOpensBelowIt() {
        // Scrolled up under the status bar: the menu mustn't start behind it.
        let button = CGRect(x: 20, y: 10, width: 40, height: 40)
        let f = BlueboxMenuPlacement.frame(anchor: button, natural: menu, in: phone)
        #expect(f.minY >= phone.minY + m)
        #expect(inside(f, phone))
    }

    @Test func aButtonScrolledOutOfSightOpensFromTheNearestEdge() {
        let gone = CGRect(x: 20, y: -400, width: 40, height: 40)
        let top = BlueboxMenuPlacement.frame(anchor: gone, natural: menu, in: phone)
        #expect(inside(top, phone))
        let below = CGRect(x: 20, y: 2000, width: 40, height: 40)
        #expect(inside(BlueboxMenuPlacement.frame(anchor: below, natural: menu, in: phone), phone))
    }

    @Test func aLongMenuShrinksToTheBiggerSide() {
        let long = CGSize(width: 300, height: 2000)
        let button = CGRect(x: 20, y: 300, width: 40, height: 40)
        let f = BlueboxMenuPlacement.frame(anchor: button, natural: long, in: phone)
        #expect(f.minY == button.maxY + g)
        #expect(f.maxY == phone.maxY - m)
    }

    @Test func aWideMenuNarrowsOnASmallScreen() {
        let small = CGRect(x: 0, y: 20, width: 320, height: 548)
        let f = BlueboxMenuPlacement.frame(anchor: CGRect(x: 280, y: 40, width: 30, height: 30),
                                           natural: CGSize(width: 340, height: 200), in: small)
        #expect(f.width == 320 - m * 2)
        #expect(inside(f, small))
    }

    @Test func aButtonAsTallAsTheScreenGetsTheMenuOverIt() {
        let tall = CGRect(x: 20, y: 60, width: 200, height: 780)
        let f = BlueboxMenuPlacement.frame(anchor: tall, natural: menu, in: phone)
        #expect(f.height == menu.height)
        #expect(inside(f, phone))
    }

    @Test func everywhereOnAMacWindowStaysInside() {
        // Below a 52-point title bar, every anchor across the window.
        let window = CGRect(x: 0, y: 52, width: 900, height: 600)
        for x in stride(from: -50.0, through: 950, by: 50) {
            for y in stride(from: -50.0, through: 700, by: 25) {
                let f = BlueboxMenuPlacement.frame(anchor: CGRect(x: x, y: y, width: 30, height: 24),
                                                   natural: menu, in: window)
                #expect(inside(f, window), "anchor at \(x), \(y) put the menu at \(f)")
            }
        }
    }
}
