@testable import AppBundle
import Common
import Testing

/// The test monitor is 1920x1080 (see `MonitorInfo.swift`), and `layoutWorkspace` shaves 1pt off
/// the height to work around a macOS quirk, so every expected height below is 1079-based.
///
/// With the default 50/25 config that puts the stage at x=480 w=960, the leading slot at x=0 w=480
/// and the trailing one at x=1440 w=480.
@MainActor
@Suite(.serializedGlobally)
struct StageLayoutTest {
    init() { setUpWorkspacesForTests() }

    @Test func testLoneChildSitsInTheCenter() async throws {
        let workspace = stageWorkspace(windowCount: 1)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), ["x=480.0 y=0.0 w=960.0 h=1079.0"])
    }

    @Test func testSecondChildFlanksTheStageOnTheLeadingSide() async throws {
        let workspace = stageWorkspace(windowCount: 2)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=480.0 h=1079.0",   // leading
            "x=480.0 y=0.0 w=960.0 h=1079.0", // stage
        ])
    }

    @Test func testThreeChildrenAre25_50_25() async throws {
        let workspace = stageWorkspace(windowCount: 3)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=480.0 h=1079.0",
            "x=480.0 y=0.0 w=960.0 h=1079.0",
            "x=1440.0 y=0.0 w=480.0 h=1079.0",
        ])
    }

    @Test func testSideChildrenStackAlongTheOppositeOrientation() async throws {
        let workspace = stageWorkspace(windowCount: 5)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=480.0 h=539.5",      // leading, top
            "x=0.0 y=539.5 w=480.0 h=539.5",    // leading, bottom
            "x=480.0 y=0.0 w=960.0 h=1079.0",   // stage
            "x=1440.0 y=0.0 w=480.0 h=539.5",   // trailing, top
            "x=1440.0 y=539.5 w=480.0 h=539.5", // trailing, bottom
        ])
    }

    @Test func testEmptySlotsDontResizeTheStage() async throws {
        // The slots are a fixed share of the monitor, so the stage keeps its geometry no matter how
        // many children flank it
        for count in 1 ... 6 {
            setUpWorkspacesForTests()
            let workspace = stageWorkspace(windowCount: count)
            try await workspace.layoutWorkspace()
            assertEquals(rects(workspace)[count / 2], "x=480.0 y=0.0 w=960.0 h=1079.0")
        }
    }

    @Test func testInnerGapsShrinkEveryInternalEdge() async throws {
        config.gaps = Gaps(inner: .init(vertical: 8, horizontal: 8), outer: .init(left: 0, bottom: 0, top: 0, right: 0))
        let workspace = stageWorkspace(windowCount: 4)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=476.0 h=535.5",      // half a gap on the edge facing the stage only
            "x=0.0 y=543.5 w=476.0 h=535.5",    // and a full gap between the two stacked children
            "x=484.0 y=0.0 w=952.0 h=1079.0",   // half a gap on both of the stage's edges
            "x=1444.0 y=0.0 w=476.0 h=1079.0",
        ])
    }

    @Test func testProportionsComeFromTheConfig() async throws {
        config.stage = StageConfig(centerPercent: 60, sidePercent: 20)
        let workspace = stageWorkspace(windowCount: 3)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=384.0 h=1079.0",
            "x=384.0 y=0.0 w=1152.0 h=1079.0",
            "x=1536.0 y=0.0 w=384.0 h=1079.0",
        ])
    }

    @Test func testSideSlotNeverEatsIntoTheStage() async throws {
        // 70 + 2 * 30 asks for 130% of the monitor. The stage wins, the sides take what's left
        config.stage = StageConfig(centerPercent: 70, sidePercent: 30)
        let workspace = stageWorkspace(windowCount: 3)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=288.0 h=1079.0",
            "x=288.0 y=0.0 w=1344.0 h=1079.0",
            "x=1632.0 y=0.0 w=288.0 h=1079.0",
        ])
    }

    @Test func testVerticalStageIsTheTransposedLayout() async throws {
        let workspace = stageWorkspace(windowCount: 3)
        workspace.rootTilingContainer.changeOrientation(.v)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=1920.0 h=269.75",
            "x=0.0 y=269.75 w=1920.0 h=539.5",
            "x=0.0 y=809.25 w=1920.0 h=269.75",
        ])
    }

    @Test func testCrowdedSideFansOutInsteadOfDividing() async throws {
        // Two children would get 539.5 each, under the 600 minimum, so the slot accordions:
        // every child takes the whole slot, offset by the accordion padding
        config.stage = StageConfig(centerPercent: 50, sidePercent: 25, sideMinSize: 600)
        let workspace = stageWorkspace(windowCount: 4)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=480.0 h=1049.0",     // leading, first of the run
            "x=0.0 y=30.0 w=480.0 h=1049.0",    // leading, last of the run
            "x=480.0 y=0.0 w=960.0 h=1079.0",   // the stage is untouched
            "x=1440.0 y=0.0 w=480.0 h=1079.0",  // a run of one always divides
        ])
    }

    @Test func testSideDividesWhileItFits() async throws {
        // Same 4 children, but now 539.5 clears the minimum
        config.stage = StageConfig(centerPercent: 50, sidePercent: 25, sideMinSize: 500)
        let workspace = stageWorkspace(windowCount: 4)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=480.0 h=539.5",
            "x=0.0 y=539.5 w=480.0 h=539.5",
            "x=480.0 y=0.0 w=960.0 h=1079.0",
            "x=1440.0 y=0.0 w=480.0 h=1079.0",
        ])
    }

    @Test func testFanningOutIsPerSlot() async throws {
        // The threshold is checked per slot, and the paddings point at the hidden windows: double
        // padding next to the most recent child of the run, single at the ends
        config.stage = StageConfig(centerPercent: 50, sidePercent: 25, sideMinSize: 600)
        let workspace = stageWorkspace(windowCount: 6)
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "x=0.0 y=0.0 w=480.0 h=1049.0",     // leading: first
            "x=0.0 y=0.0 w=480.0 h=1019.0",     // leading: just before the run's most recent
            "x=0.0 y=30.0 w=480.0 h=1049.0",    // leading: last (and most recent)
            "x=480.0 y=0.0 w=960.0 h=1079.0",   // stage
            "x=1440.0 y=0.0 w=480.0 h=1049.0",  // trailing: first
            "x=1440.0 y=30.0 w=480.0 h=1049.0", // trailing: last
        ])
    }

    @Test func testFanningOutIsOffByDefault() async throws {
        assertEquals(StageConfig().sideMinSize, 0)
        let workspace = stageWorkspace(windowCount: 6)
        try await workspace.layoutWorkspace()
        // 3 per side, divided: (1079 - 2 * 0) / 3
        assertEquals(rects(workspace)[0], "x=0.0 y=0.0 w=480.0 h=359.6666666666667")
    }

    @Test func testNewChildNeverPushesAnotherOffTheStage() {
        let root = Workspace.get(byName: name).rootTilingContainer
        root.layout = .stage

        for id in UInt64(1) ... 6 {
            TestWindow.new(id: OpaqueWindowId(id), parent: root, index: root.indexForNewStageChild)
            // Window 1 got there first and it stays there
            assertEquals(onStage(root)?.windowId, 1)
        }
        // Sides grow outwards from the stage, tie going to the leading one
        assertEquals(root.children.map { ($0 as? Window)?.windowId }, [2, 4, 6, 1, 3, 5])
    }
    @Test func testVirtualRectsTileTheParentsVirtualRect() async throws {
        // The virtual rects are what mouse hit-testing reads, so they must cover the container
        // without the gaps, and come from the parent's virtual rect: at the root that one is
        // 1080 tall, while the physical one lost 1pt to the macOS quirk
        config.gaps = Gaps(inner: .init(vertical: 8, horizontal: 8), outer: .init(left: 0, bottom: 0, top: 0, right: 0))
        let workspace = stageWorkspace(windowCount: 4)
        try await workspace.layoutWorkspace()
        assertEquals(virtualRects(workspace), [
            "x=0.0 y=0.0 w=480.0 h=540.0",   // leading, top
            "x=0.0 y=540.0 w=480.0 h=540.0", // leading, bottom
            "x=480.0 y=0.0 w=960.0 h=1080.0",
            "x=1440.0 y=0.0 w=480.0 h=1080.0",
        ])
    }

    @Test func testTombstonesTakeNoSlot() async throws {
        // A closed or invisible window stays in the tree as a tombstone. It must not hold a slot,
        // or the stage would drift off center while it lingers
        let workspace = stageWorkspace(windowCount: 4)
        let root = workspace.rootTilingContainer
        (root.children[0] as! Window).lifeStatus = .dead
        try await workspace.layoutWorkspace()
        assertEquals(rects(workspace), [
            "NO-RECT",                        // the tombstone isn't laid out
            "x=0.0 y=0.0 w=480.0 h=1079.0",   // leading
            "x=480.0 y=0.0 w=960.0 h=1079.0", // stage
            "x=1440.0 y=0.0 w=480.0 h=1079.0",
        ])
    }

    @Test func testNewChildSkipsTombstonesToKeepTheStage() {
        let root = Workspace.get(byName: name).rootTilingContainer
        root.layout = .stage
        TestWindow.new(id: 1, parent: root).lifeStatus = .dead
        TestWindow.new(id: 2, parent: root)
        TestWindow.new(id: 3, parent: root).lifeStatus = .invisible
        TestWindow.new(id: 4, parent: root)
        TestWindow.new(id: 5, parent: root)
        assertEquals(onStage(root)?.windowId, 4) // Inhabited: [2, 4, 5]

        TestWindow.new(id: 6, parent: root, index: root.indexForNewStageChild)
        assertEquals(onStage(root)?.windowId, 4)
        assertEquals(root.inhabitedChildren.map { ($0 as? Window)?.windowId }, [2, 6, 4, 5])
    }
}

@MainActor
private func stageWorkspace(windowCount: Int) -> Workspace {
    let workspace = Workspace.get(byName: "stage-layout-test")
    let root = workspace.rootTilingContainer
    root.layout = .stage
    for id in 0 ..< windowCount {
        TestWindow.new(id: OpaqueWindowId(UInt64(id + 1)), parent: root)
    }
    return workspace
}

@MainActor
private func onStage(_ container: TilingContainer) -> Window? {
    let inhabited = container.inhabitedChildren
    return inhabited.getOrNil(atIndex: inhabited.count / 2) as? Window
}

@MainActor
private func rects(_ workspace: Workspace) -> [String] {
    workspace.rootTilingContainer.children.map { child in
        guard let rect = (child as? TestWindow)?.rectForTest else { return "NO-RECT" }
        return "x=\(rect.topLeftX) y=\(rect.topLeftY) w=\(rect.width) h=\(rect.height)"
    }
}

@MainActor
private func virtualRects(_ workspace: Workspace) -> [String] {
    workspace.rootTilingContainer.children.map { child in
        guard let rect = child.lastAppliedLayoutVirtualRect else { return "NO-RECT" }
        return "x=\(rect.topLeftX) y=\(rect.topLeftY) w=\(rect.width) h=\(rect.height)"
    }
}
