import CodexBarCore
import CoreGraphics
import Foundation
import Testing
@testable import CodexBar

struct NotchSurfaceCoordinatorTests {
    @Test
    @MainActor
    func `a flat external display has its own surface even without the built in screen`() throws {
        let fixture = try Fixture()
        fixture.coordinator.reconcileDisplays([fixture.builtIn, fixture.external])

        let internalSurface = try #require(fixture.surfaces[fixture.builtIn.id])
        let externalSurface = try #require(fixture.surfaces[fixture.external.id])
        #expect(fixture.builtIn.layout.hasPhysicalNotch)
        #expect(!fixture.external.layout.hasPhysicalNotch)
        #expect(fixture.external.layout.stageFrame.maxY == fixture.external.frame.maxY)

        fixture.coordinator.reconcileDisplays([fixture.external])
        #expect(internalSurface.didTearDown)
        #expect(fixture.surfaces[fixture.external.id] === externalSurface)
        #expect(!externalSurface.didTearDown)
        #expect(fixture.coordinator.isActive)
    }

    @Test
    @MainActor
    func `both surfaces get the task but only the trigger screen gets the automatic reminder`() throws {
        let fixture = try Fixture()
        fixture.coordinator.reconcileDisplays([fixture.builtIn, fixture.external])
        let internalSurface = try #require(fixture.surfaces[fixture.builtIn.id])
        let externalSurface = try #require(fixture.surfaces[fixture.external.id])

        fixture.attention = Self.attention("completed", kind: .turnCompleted)
        fixture.coordinator.refreshAll(pointer: fixture.external.frame.origin)
        #expect(internalSurface.taskID == "completed")
        #expect(externalSurface.taskID == "completed")
        #expect(internalSurface.automaticScene == nil)
        #expect(externalSurface.automaticScene == .done)

        fixture.coordinator.refreshAll(pointer: fixture.builtIn.frame.origin)
        #expect(internalSurface.automaticScene == nil)
        #expect(externalSurface.automaticScene == .done)

        fixture.attention = Self.attention("next", kind: .turnCompleted)
        fixture.coordinator.refreshAll(pointer: fixture.builtIn.frame.origin)
        #expect(internalSurface.automaticScene == .done)
        #expect(externalSurface.automaticScene == nil)
    }

    @Test
    @MainActor
    func `unplugging the reminder screen moves a pending approval but does not replay a completion`() throws {
        let fixture = try Fixture()
        let displays = [fixture.builtIn, fixture.external]
        fixture.coordinator.reconcileDisplays(displays)
        let internalSurface = try #require(fixture.surfaces[fixture.builtIn.id])

        fixture.attention = Self.attention("completed", kind: .turnCompleted)
        fixture.coordinator.refreshAll(pointer: fixture.external.frame.origin)
        fixture.coordinator.reconcileDisplays([fixture.builtIn])
        #expect(internalSurface.automaticScene == nil)

        fixture.coordinator.reconcileDisplays(displays)
        let externalSurface = try #require(fixture.surfaces[fixture.external.id])
        #expect(externalSurface.automaticScene == nil)
        fixture.pendingApproval = try Self.approval()
        fixture.coordinator.refreshAll(pointer: fixture.external.frame.origin)
        #expect(externalSurface.automaticScene == .approval)
        #expect(internalSurface.automaticScene == nil)

        fixture.coordinator.reconcileDisplays([fixture.builtIn])
        #expect(externalSurface.didTearDown)
        #expect(internalSurface.automaticScene == .approval)
    }

    @Test
    func `surface reconciliation creates and removes exact display ids`() {
        let change = NotchSurfaceReconciler.diff(existing: [1, 2], desired: [2, 3])

        #expect(change.added == [3])
        #expect(change.removed == [1])
        #expect(change.retained == [2])
    }

    @Test
    func `fullscreen suppresses hover and click but not task attention`() {
        #expect(!NotchSurfaceVisibilityPolicy.shouldExpand(trigger: .hover, isFullscreen: true))
        #expect(!NotchSurfaceVisibilityPolicy.shouldExpand(trigger: .click, isFullscreen: true))
        #expect(NotchSurfaceVisibilityPolicy.shouldExpand(trigger: .taskAttention, isFullscreen: true))
    }

    @Test
    func `fullscreen detector requires a window to cover the target display`() {
        let screen = CGRect(x: 1920, y: -200, width: 2560, height: 1440)

        #expect(NotchFullscreenDetector.coversDisplay(windowFrame: screen, screenFrame: screen))
        #expect(!NotchFullscreenDetector.coversDisplay(
            windowFrame: screen.insetBy(dx: 0, dy: 24),
            screenFrame: screen))
    }

    private static func attention(_ id: String, kind: AgentTaskEventKind) -> AgentTaskAttention? {
        AgentTaskAttention(event: AgentTaskEvent(
            id: id,
            provider: .claude,
            sessionID: "session",
            turnID: nil,
            kind: kind,
            occurredAt: Date(),
            projectPath: nil,
            transcriptPath: nil,
            taskTitle: nil,
            source: .hook))
    }

    private static func approval() throws -> AgentTaskPendingApproval {
        let data = Data(#"{"hook_event_name":"PermissionRequest","session_id":"fixture","tool_name":"Read"}"#.utf8)
        let request = AgentTaskApprovalRequest(provider: .claude, requestID: "approval", payload: data)
        let payload = try #require(AgentTaskApprovalPayload(hookPayload: data))
        return AgentTaskPendingApproval(request: request, payload: payload, now: Date())
    }

    @MainActor
    private final class Fixture {
        let builtIn: NotchSurfaceDisplay
        let external: NotchSurfaceDisplay
        var attention: AgentTaskAttention?
        var pendingApproval: AgentTaskPendingApproval?
        var surfaces: [CGDirectDisplayID: RecordingSurface] = [:]

        lazy var coordinator = NotchSurfaceCoordinator(
            makeContent: { [unowned self] in
                NotchBarContentSnapshot(
                    selectedProvider: .codex,
                    cardProvider: .codex,
                    enabledProviders: [],
                    pill: NotchPillContent(text: nil, icon: nil, isRefreshing: false),
                    cardModel: nil,
                    taskAggregates: [:],
                    hookHealth: [:],
                    attention: self.attention,
                    activeSession: nil,
                    pendingApproval: self.pendingApproval,
                    hidePersonalInfo: false)
            },
            makeController: { [unowned self] display in
                let surface = RecordingSurface()
                self.surfaces[display.id] = surface
                return surface
            })

        init() throws {
            let builtInFrame = CGRect(x: 0, y: 0, width: 1440, height: 932)
            let externalFrame = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
            self.builtIn = try NotchSurfaceDisplay(id: 1, frame: builtInFrame, layout: #require(NotchGeometry.layout(
                screenFrame: builtInFrame,
                leftArea: CGRect(x: 0, y: 904, width: 642, height: 28),
                rightArea: CGRect(x: 798, y: 904, width: 642, height: 28))))
            self.external = try NotchSurfaceDisplay(id: 2, frame: externalFrame, layout: #require(NotchGeometry.layout(
                screenFrame: externalFrame,
                leftArea: nil,
                rightArea: nil)))
        }
    }

    @MainActor
    private final class RecordingSurface: NotchSurface {
        var taskID: String?
        var automaticScene: IslandScene?
        var didTearDown = false
        var expansionOriginInScreen: CGPoint? {
            nil
        }

        func update(display _: NotchSurfaceDisplay) {}

        func refreshContent(_ content: NotchBarContentSnapshot, automaticAttention: NotchSurfaceAttention?) {
            self.taskID = content.attention?.id
            self.automaticScene = automaticAttention?.scene
        }

        func collapseForExternalAttention() {}
        func collapseAttention() {}
        func toggle() {}

        func teardown() {
            self.didTearDown = true
        }
    }
}
