import AppKit
import CoreGraphics
import ObjectiveC.runtime
import SwiftUI
import Testing
@testable import CodexBar

struct NotchGeometryTests {
    @Test
    func `layout derives the notch rect from both auxiliary menu bar areas`() throws {
        let layout = try #require(NotchGeometry.layout(
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 932),
            leftArea: CGRect(x: 0, y: 904, width: 642, height: 28),
            rightArea: CGRect(x: 798, y: 904, width: 642, height: 28)))

        #expect(layout.anchorRect == CGRect(x: 642, y: 904, width: 156, height: 28))
        #expect(layout.hasPhysicalNotch)
    }

    @Test
    func `dormant frame hugs the notch and reaches slightly below it`() throws {
        let layout = try #require(NotchGeometry.layout(
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 932),
            leftArea: CGRect(x: 0, y: 904, width: 642, height: 28),
            rightArea: CGRect(x: 798, y: 904, width: 642, height: 28)))

        #expect(layout.dormantFrame.midX == layout.anchorRect.midX)
        #expect(layout.dormantFrame.maxY == 932)
        #expect(layout.dormantFrame.width == layout.anchorRect.width + NotchGeometry.dormantSideGrab * 2)
        #expect(layout.dormantFrame.height == layout.anchorRect.height + NotchGeometry.dormantBottomGrab)
        #expect(layout.dormantFrame.minY < layout.anchorRect.minY)
    }

    @Test
    func `stage frame is centered on the notch and anchored to the top of the screen`() throws {
        let layout = try #require(NotchGeometry.layout(
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 932),
            leftArea: CGRect(x: 0, y: 904, width: 642, height: 28),
            rightArea: CGRect(x: 798, y: 904, width: 642, height: 28),
            stageWidth: 600,
            stageHeight: 520))

        #expect(layout.stageFrame == CGRect(x: 420, y: 412, width: 600, height: 520))
        #expect(layout.stageFrame.midX == layout.anchorRect.midX)
        #expect(layout.stageFrame.maxY == 932)
        #expect(layout.stageFrame.height > layout.dormantFrame.height)
    }

    @Test
    func `layout clamps oversized frames to the screen bounds`() throws {
        let layout = try #require(NotchGeometry.layout(
            screenFrame: CGRect(x: 0, y: 0, width: 180, height: 200),
            leftArea: CGRect(x: 0, y: 172, width: 70, height: 28),
            rightArea: CGRect(x: 110, y: 172, width: 70, height: 28),
            stageWidth: 600,
            stageHeight: 520))

        #expect(layout.stageFrame == CGRect(x: 0, y: 0, width: 180, height: 200))
        #expect(layout.dormantFrame.minX >= 0)
        #expect(layout.dormantFrame.maxX <= 180)
    }

    @Test
    func `notchless layout centers the island at the top edge of the screen`() throws {
        let layout = try #require(NotchGeometry.layout(
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 932),
            leftArea: nil,
            rightArea: nil))

        #expect(!layout.hasPhysicalNotch)
        #expect(layout.anchorRect.midX == 720)
        #expect(layout.anchorRect.maxY == 932)
        #expect(layout.stageFrame.maxY == 932)
    }

    @Test
    func `notchless anchor honors negative and offset display origins`() throws {
        let layout = try #require(NotchGeometry.layout(
            screenFrame: CGRect(x: 1920, y: -200, width: 2560, height: 1440),
            leftArea: nil,
            rightArea: nil))

        #expect(layout.anchorRect.midX == 3200)
        #expect(layout.anchorRect.maxY == 1240)
        #expect(layout.stageFrame.minX >= 1920)
        #expect(layout.stageFrame.minY >= -200)
    }

    @MainActor
    @Test
    func `shell presentation grows inside one fixed stage`() {
        let state = NotchBarState()
        state.notchSize = CGSize(width: 156, height: 28)

        state.scene = .compact
        #expect(state.shellPresentation.totalWidth == 156)
        #expect(state.shellPresentation.height == 28)

        state.scene = .overview
        #expect(state.shellPresentation.totalWidth == 456)
        #expect(state.shellPresentation.height == IslandSceneMetrics.height(.overview, cardCount: 0))
        #expect(NotchGeometry.stageWidth == 560)
        #expect(NotchGeometry.stageHeight == 520)
    }

    @MainActor
    @Test
    func `detail plan still reserves room when no usage data has arrived`() {
        let plan = NotchDetailPlan(card: nil)

        #expect(plan.primary == nil)
        #expect(plan.visibleRowCount == 0)
        #expect(plan.rowsHeight == 0)
        #expect(plan.stats.isEmpty)
        #expect(plan.height == NotchDetailPlan.heroHeight
            + NotchDetailPlan.footerHeight
            + NotchDetailPlan.bottomInset)
        #expect(!plan.emptyMessage.isEmpty)
    }

    @MainActor
    @Test
    func `panel can host controls without stealing main window status`() {
        let panel = NotchBarPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)

        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
    }

    @MainActor
    @Test
    func `panel refuses to be pushed out from under the menu bar`() {
        let panel = NotchBarPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        let proposed = NSRect(x: 100, y: 800, width: 500, height: 400)

        #expect(panel.constrainFrameRect(proposed, to: nil) == proposed)
    }

    @MainActor
    @Test
    func `hosting view does not publish content derived sizing constraints`() {
        let hosting = NotchIslandHostingView(rootView: EmptyView())

        #expect(hosting.sizingOptions.isEmpty)
    }

    @MainActor
    @Test
    func `hosting view suppresses SwiftUI window layout resizing`() throws {
        let selector = NSSelectorFromString("windowDidLayout")
        let inherited = try #require(class_getInstanceMethod(NSHostingView<EmptyView>.self, selector))
        let specialized = try #require(class_getInstanceMethod(
            NotchIslandHostingView<EmptyView>.self,
            selector))

        #expect(method_getImplementation(specialized) != method_getImplementation(inherited))
    }

    @Test
    func `stage window passes clicks through outside the visible island`() {
        let hoverZone = CGRect(x: 600, y: 700, width: 240, height: 180)

        #expect(!NotchMouseEventPolicy.ignoresMouseEvents(
            pointerLocation: CGPoint(x: 720, y: 800),
            hoverZone: hoverZone,
            isFixture: true))
        #expect(NotchMouseEventPolicy.ignoresMouseEvents(
            pointerLocation: CGPoint(x: 720, y: 500),
            hoverZone: hoverZone,
            isFixture: true))
    }

    @Test
    func `accent ramp escalates from calm to critical as the quota drains`() {
        let calm = NotchPalette.accent(usedFraction: 0.2)
        let warning = NotchPalette.accent(usedFraction: 0.7)
        let critical = NotchPalette.accent(usedFraction: 0.95)

        #expect(calm.start == NotchPalette.mint)
        #expect(warning.start == NotchPalette.sun)
        #expect(critical.start == NotchPalette.coral)
    }

    @Test
    func `used fraction inverts metrics that count remaining quota`() {
        let remaining = UsageMenuCardView.Model.Metric(
            id: "left",
            title: "Session",
            percent: 30,
            percentStyle: .left,
            resetText: nil,
            detailText: nil,
            detailLeftText: nil,
            detailRightText: nil,
            pacePercent: nil,
            paceOnTop: false)
        let used = UsageMenuCardView.Model.Metric(
            id: "used",
            title: "Session",
            percent: 30,
            percentStyle: .used,
            resetText: nil,
            detailText: nil,
            detailLeftText: nil,
            detailRightText: nil,
            pacePercent: nil,
            paceOnTop: false)

        #expect(abs(NotchPalette.usedFraction(for: remaining) - 0.7) < 0.0001)
        #expect(abs(NotchPalette.usedFraction(for: used) - 0.3) < 0.0001)
    }
}
