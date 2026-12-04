import AppKit
import CoreGraphics

enum NotchSurfaceReconciler {
    struct Change: Equatable {
        let added: [CGDirectDisplayID]
        let removed: [CGDirectDisplayID]
        let retained: [CGDirectDisplayID]
    }

    static func diff(
        existing: Set<CGDirectDisplayID>,
        desired: Set<CGDirectDisplayID>)
        -> Change
    {
        Change(
            added: desired.subtracting(existing).sorted(),
            removed: existing.subtracting(desired).sorted(),
            retained: existing.intersection(desired).sorted())
    }
}

enum NotchSurfaceVisibilityPolicy {
    enum Trigger {
        case hover
        case click
        case taskAttention
    }

    static func shouldExpand(trigger: Trigger, isFullscreen: Bool) -> Bool {
        !isFullscreen || trigger == .taskAttention
    }
}

enum NotchFullscreenDetector {
    static func coversDisplay(windowFrame: CGRect, screenFrame: CGRect) -> Bool {
        let tolerance: CGFloat = 1
        return abs(windowFrame.minX - screenFrame.minX) <= tolerance
            && abs(windowFrame.minY - screenFrame.minY) <= tolerance
            && abs(windowFrame.width - screenFrame.width) <= tolerance
            && abs(windowFrame.height - screenFrame.height) <= tolerance
    }

    @MainActor
    static func isFullscreen(on screenFrame: CGRect) -> Bool {
        guard let application = NSWorkspace.shared.frontmostApplication,
              let windowInfo = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID) as? [[String: Any]]
        else { return false }

        let primaryMaxY = NSScreen.screens.first { candidate in
            guard let number = candidate.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return false }
            return number.uint32Value == CGMainDisplayID()
        }?.frame.maxY ?? NSScreen.screens.first?.frame.maxY ?? 0

        return windowInfo.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
                == application.processIdentifier,
                (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let quartzFrame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            let appKitFrame = CGRect(
                x: quartzFrame.minX,
                y: primaryMaxY - quartzFrame.maxY,
                width: quartzFrame.width,
                height: quartzFrame.height)
            return self.coversDisplay(windowFrame: appKitFrame, screenFrame: screenFrame)
        }
    }
}

struct NotchSurfaceDisplay {
    let id: CGDirectDisplayID
    let frame: CGRect
    let layout: NotchBarLayout
}

struct NotchSurfaceAttention {
    let id: String
    let scene: IslandScene
}

@MainActor
protocol NotchSurface: AnyObject {
    var expansionOriginInScreen: CGPoint? { get }

    func update(display: NotchSurfaceDisplay)
    func refreshContent(_ content: NotchBarContentSnapshot, automaticAttention: NotchSurfaceAttention?)
    func collapseForExternalAttention()
    func collapseAttention()
    func toggle()
    func teardown()
}

@MainActor
final class NotchSurfaceCoordinator {
    typealias ControllerFactory = @MainActor (NotchSurfaceDisplay) -> any NotchSurface

    private struct AttentionRoute {
        let attentionID: String
        var displayID: CGDirectDisplayID?
    }

    private var controllers: [CGDirectDisplayID: any NotchSurface] = [:]
    private var displays: [NotchSurfaceDisplay] = []
    private var attentionRoute: AttentionRoute?
    private var routedAttention = IslandPresentedAttention()
    private let makeContent: @MainActor () -> NotchBarContentSnapshot
    private let makeController: ControllerFactory

    init(makeContent: @escaping @MainActor () -> NotchBarContentSnapshot, makeController: @escaping ControllerFactory) {
        self.makeContent = makeContent
        self.makeController = makeController
    }

    var isActive: Bool {
        !self.controllers.isEmpty
    }

    func reconcileScreens(_ screens: [NSScreen] = NSScreen.screens) {
        let displays = screens.compactMap { screen -> NotchSurfaceDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let layout = NotchGeometry.layout(on: screen)
            else { return nil }
            return NotchSurfaceDisplay(id: number.uint32Value, frame: screen.frame, layout: layout)
        }
        self.reconcileDisplays(displays)
    }

    func reconcileDisplays(_ displays: [NotchSurfaceDisplay]) {
        self.displays = displays
        let desired = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0) })
        let change = NotchSurfaceReconciler.diff(
            existing: Set(self.controllers.keys),
            desired: Set(desired.keys))

        if let displayID = self.attentionRoute?.displayID, desired[displayID] == nil {
            self.attentionRoute?.displayID = nil
        }

        for id in change.removed {
            self.controllers.removeValue(forKey: id)?.teardown()
        }
        for id in change.retained {
            guard let display = desired[id] else { continue }
            self.controllers[id]?.update(display: display)
        }
        for id in change.added {
            guard let display = desired[id] else { continue }
            self.controllers[id] = self.makeController(display)
        }
        self.refreshAll()
    }

    func refreshAll(pointer: CGPoint = NSEvent.mouseLocation) {
        guard self.isActive else { return }
        let content = self.makeContent()
        let attention = content.automaticAttention
        let previousDisplayID = self.attentionRoute?.displayID
        self.routeAttention(attention, pointer: pointer)
        let targetDisplayID = self.attentionRoute?.displayID

        if let previousDisplayID, let targetDisplayID, previousDisplayID != targetDisplayID {
            self.controllers[previousDisplayID]?.collapseForExternalAttention()
        }
        for (id, controller) in self.controllers {
            controller.refreshContent(content, automaticAttention: id == targetDisplayID ? attention : nil)
            if attention == nil { controller.collapseAttention() }
        }
    }

    func toggle(pointer: CGPoint = NSEvent.mouseLocation) {
        self.targetController(pointer: pointer)?.toggle()
    }

    func expansionOrigin(pointer: CGPoint = NSEvent.mouseLocation) -> CGPoint? {
        self.targetController(pointer: pointer)?.expansionOriginInScreen
    }

    func teardown() {
        self.controllers.values.forEach { $0.teardown() }
        self.controllers.removeAll()
        self.displays.removeAll()
        self.attentionRoute = nil
        self.routedAttention = IslandPresentedAttention()
    }

    private func targetController(pointer: CGPoint) -> (any NotchSurface)? {
        self.targetDisplay(pointer: pointer).flatMap { self.controllers[$0.id] }
    }

    private func targetDisplay(pointer: CGPoint) -> NotchSurfaceDisplay? {
        self.displays.first { $0.frame.contains(pointer) } ?? self.displays.first
    }

    private func routeAttention(_ attention: NotchSurfaceAttention?, pointer: CGPoint) {
        guard let attention else {
            self.attentionRoute = nil
            return
        }
        if self.attentionRoute?.attentionID == attention.id {
            if self.attentionRoute?.displayID == nil, attention.scene == .approval {
                self.attentionRoute?.displayID = self.displays.first?.id
            }
            return
        }

        self.attentionRoute = nil
        // A refresh or a return to the front of the queue must not move an existing alert.
        guard let display = self.targetDisplay(pointer: pointer), self.routedAttention.markIfNew(attention.id)
        else { return }
        self.attentionRoute = AttentionRoute(attentionID: attention.id, displayID: display.id)
    }
}
