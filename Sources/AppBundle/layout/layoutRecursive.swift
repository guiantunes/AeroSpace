import AppKit
import Common

extension Workspace {
    @MainActor
    func layoutWorkspace() async throws { // todo revisit API
        if isEffectivelyEmpty { return }
        let rect = workspaceMonitorInfo.visibleRectPaddedByOuterGaps
        // If monitors are aligned vertically and the monitor below has smaller width, then macOS may not allow the
        // window on the upper monitor to take full width. rect.height - 1 resolves this problem
        // But I also faced this problem in monitors horizontal configuration. ¯\_(ツ)_/¯
        try await layoutRecursive(rect.topLeftCorner, width: rect.width, height: rect.height - 1, virtual: rect, LayoutContext(self))
    }
}

extension TreeNode {
    @MainActor
    fileprivate func layoutRecursive(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let physicalRect = Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height)
        switch nodeCases {
            case .monitor(let it):
                try await it.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: it)
                    .layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .workspacesContainer: die()
            case .workspace(let workspace):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                try await workspace.rootTilingContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
                try await workspace.floatingWindowsContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .floatingWindowsContainer(let container):
                let windows = container.children.filterIsInstance(of: Window.self)
                // todo make it parallel among different workspaces. Get rid of 'try await'
                let cm = CancellationMode.cancellable
                let rects = try await windows.mapConcurrentlyOnMain(cm) { try await $0.getAxRect(cm) } // Probably not idempotent
                for (window, windowRect) in zip(windows, rects) {
                    window.lastAppliedLayoutPhysicalRect = nil
                    window.lastAppliedLayoutVirtualRect = nil
                    window.layoutFloatingWindow(context, windowRect)
                }
            case .window(let window):
                if window.windowId != currentlyManipulatedWithMouseWindowId {
                    lastAppliedLayoutVirtualRect = virtual
                    if window.isFullscreen && window == context.workspace.rootTilingContainer.mostRecentWindowRecursive {
                        lastAppliedLayoutPhysicalRect = nil
                        window.layoutFullscreen(context)
                    } else {
                        lastAppliedLayoutPhysicalRect = physicalRect
                        window.isFullscreen = false
                        window.setAxFrame(point, CGSize(width: width, height: height))
                    }
                }
            case .tilingContainer(let container):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                switch container.layout {
                    case .tiles:
                        try await container.layoutTiles(point, width: width, height: height, virtual: virtual, context)
                    case .accordion:
                        try await container.layoutAccordion(point, width: width, height: height, virtual: virtual, context)
                    case .stage:
                        try await container.layoutStage(point, width: width, height: height, virtual: virtual, context)
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
                return // Nothing to do for weirdos
        }
    }
}

private struct LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps

    @MainActor
    init(_ workspace: Workspace) {
        self.workspace = workspace
        self.resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitorInfo)
    }
}

extension Window {
    @MainActor
    fileprivate func layoutFloatingWindow(_ context: LayoutContext, _ windowRect: Rect?) {
        let workspace = context.workspace
        let currentMonitor = windowRect?.center.monitorApproximation
        if let currentMonitor, let windowRect, workspace != currentMonitor.visibleWorkspace {
            let windowTopLeftCorner = windowRect.topLeftCorner
            let xProportion = (windowTopLeftCorner.x - currentMonitor.visibleRect.topLeftX) / currentMonitor.visibleRect.width
            let yProportion = (windowTopLeftCorner.y - currentMonitor.visibleRect.topLeftY) / currentMonitor.visibleRect.height

            let workspaceRect = workspace.workspaceMonitorInfo.visibleRect
            var newX = workspaceRect.topLeftX + xProportion * workspaceRect.width
            var newY = workspaceRect.topLeftY + yProportion * workspaceRect.height

            let windowWidth = windowRect.width
            let windowHeight = windowRect.height
            newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
            newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))

            setAxFrame(Point(x: newX, y: newY), nil)
        }
        if isFullscreen {
            layoutFullscreen(context)
            isFullscreen = false
        }
    }

    @MainActor
    fileprivate func layoutFullscreen(_ context: LayoutContext) {
        let monitorRect = noOuterGapsInFullscreen
            ? context.workspace.workspaceMonitorInfo.visibleRect
            : context.workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
        setAxFrame(monitorRect.topLeftCorner, CGSize(width: monitorRect.width, height: monitorRect.height))
    }
}

extension TilingContainer {
    @MainActor
    fileprivate func layoutTiles(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        var point = point
        var virtualPoint = virtual.topLeftCorner

        let inhabitedChildren = inhabitedChildren

        guard let delta = ((orientation == .h ? width : height) - CGFloat(inhabitedChildren.sumOfDouble { $0.getWeight(orientation) }))
            .div(inhabitedChildren.count) else { return }

        let lastIndex = inhabitedChildren.indices.last
        for (i, child) in inhabitedChildren.enumerated() {
            child.setWeight(orientation, child.getWeight(orientation) + delta)
            let rawGap = context.resolvedGaps.inner.get(orientation).toDouble()
            // Gaps. Consider 4 cases:
            // 1. Multiple children. Layout first child
            // 2. Multiple children. Layout last child
            // 3. Multiple children. Layout child in the middle
            // 4. Single child   let rawGap = gaps.inner.get(orientation).toDouble()
            let gap = rawGap - (i == 0 ? rawGap / 2 : 0) - (i == lastIndex ? rawGap / 2 : 0)
            try await child.layoutRecursive(
                i == 0 ? point : point.addingOffset(orientation, rawGap / 2),
                width: orientation == .h ? child.hWeight - gap : width,
                height: orientation == .v ? child.vWeight - gap : height,
                virtual: Rect(
                    topLeftX: virtualPoint.x,
                    topLeftY: virtualPoint.y,
                    width: orientation == .h ? child.hWeight : width,
                    height: orientation == .v ? child.vWeight : height,
                ),
                context,
            )
            virtualPoint = orientation == .h ? virtualPoint.addingXOffset(child.hWeight) : virtualPoint.addingYOffset(child.vWeight)
            point = orientation == .h ? point.addingXOffset(child.hWeight) : point.addingYOffset(child.vWeight)
        }
    }

    @MainActor
    fileprivate func layoutAccordion(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        try await layoutAccordion(
            inhabitedChildren,
            in: Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height),
            along: orientation,
            virtual: virtual,
            context,
        )
    }

    /// Lays a run of inhabited children on top of each other along `axis`, with paddings that hint
    /// at how many windows are hidden in each direction.
    ///
    /// It takes a run rather than all the children because the `stage` layout accordions a single
    /// side slot at a time.
    @MainActor
    fileprivate func layoutAccordion(
        _ run: [TreeNode],
        in rect: Rect,
        along axis: Orientation,
        virtual: Rect,
        _ context: LayoutContext,
    ) async throws {
        guard let lastIndex = run.indices.last else { return }
        let mru = _mruChildren.first { run.contains($0) } ?? run.last
        guard let mruIndex = mru.flatMap({ run.firstIndex(of: $0) }) else { return }
        let padding = CGFloat(config.accordionPadding)
        for (index, child) in run.enumerated() {
            let (lPadding, rPadding): (CGFloat, CGFloat) = switch index {
                case 0 where run.count == 1: (0, 0)
                case 0:                      (0, padding)
                case lastIndex:              (padding, 0)
                case mruIndex - 1:           (0, 2 * padding)
                case mruIndex + 1:           (2 * padding, 0)
                default:                     (padding, padding)
            }
            let physicalRect = rect.slice(
                along: axis,
                from: rect.start(along: axis) + lPadding,
                size: rect.getDimension(axis) - lPadding - rPadding,
            )
            try await child.layoutRecursive(
                physicalRect.topLeftCorner,
                width: physicalRect.width,
                height: physicalRect.height,
                virtual: virtual,
                context,
            )
        }
    }
}

extension TilingContainer {
    /// One child is on stage: it takes `stage.center-percent` of the container, centered. The
    /// rest flank it in two side slots of `stage.side-percent` each, stacked along the opposite
    /// orientation.
    ///
    /// The slots are a fixed proportion of the container whether they are occupied or not, so a
    /// lone child sits in the center with empty space on both sides.
    ///
    /// Which child goes where is derived from its index among the inhabited children, so the layout
    /// holds no state of its own. Out of `n` of them, the first `n / 2` flank the stage on the
    /// leading side, the next one is on stage, and the rest flank it on the trailing side.
    /// Tombstones (closed or invisible windows) take no slot.
    @MainActor
    fileprivate func layoutStage(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let inhabitedChildren = inhabitedChildren
        if inhabitedChildren.isEmpty { return }
        let rect = Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height)
        let stageIndex = inhabitedChildren.count / 2 // Which is also the number of children on the leading side
        let mainGap = context.resolvedGaps.inner.get(orientation).toDouble()

        // The physical slots are where the windows go. The virtual ones are the same proportions of
        // the parent's virtual rect: the gapless tiling that mouse hit-testing and floating window
        // placement read
        let physicalSlots = stageSlots(of: rect)
        let virtualSlots = stageSlots(of: virtual)

        // A slot is padded by half an inner gap on each edge that faces another slot
        let runs: [(run: Range<Int>, gapBefore: CGFloat, gapAfter: CGFloat)] = [
            (0 ..< stageIndex, 0, mainGap / 2),
            (stageIndex ..< stageIndex + 1, mainGap / 2, mainGap / 2),
            (stageIndex + 1 ..< inhabitedChildren.count, mainGap / 2, 0),
        ]
        for (slot, run) in runs.enumerated() where !run.run.isEmpty {
            let physical = physicalSlots[slot]
            try await layoutStageSlot(
                Array(inhabitedChildren[run.run]),
                in: physical.slice(
                    along: orientation,
                    from: physical.start(along: orientation) + run.gapBefore,
                    size: physical.getDimension(orientation) - run.gapBefore - run.gapAfter,
                ),
                virtual: virtualSlots[slot],
                context,
            )
        }
    }

    /// The leading, stage and trailing slots of `rect`, gaps not taken out. The slots are a fixed
    /// proportion of the rect whether they are occupied or not
    @MainActor
    private func stageSlots(of rect: Rect) -> [Rect] {
        let mainSize = rect.getDimension(orientation)
        // Multiply before dividing, and keep the percentages integral: proportions as Double leave
        // subpixel dust in the frames (a 30% side slot next to a 70% stage landed at x=-5.7e-14)
        let stageSize = mainSize * Double(config.stage.centerPercent) / 100
        let sideSize = mainSize * Double(config.stage.effectiveSidePercent) / 100
        let stageStart = rect.start(along: orientation) + (mainSize - stageSize) / 2
        return [
            rect.slice(along: orientation, from: stageStart - sideSize, size: sideSize),
            rect.slice(along: orientation, from: stageStart, size: stageSize),
            rect.slice(along: orientation, from: stageStart + stageSize, size: sideSize),
        ]
    }

    /// Stacks a slot's children along the orientation opposite to the container's.
    ///
    /// They divide the slot, unless dividing would put each of them under `stage.side-min-size` —
    /// then they fan out in an accordion instead. The reason is macOS: a window's minimum size is
    /// declared by the app and the system ignores any `setFrame` below it, so a window that refuses
    /// to shrink overlaps its neighbours and the column stops looking divided at all. In an
    /// accordion each child gets the whole slot, which no minimum can exceed.
    @MainActor
    private func layoutStageSlot(_ run: [TreeNode], in rect: Rect, virtual: Rect, _ context: LayoutContext) async throws {
        let axis = orientation.opposite
        let gap = context.resolvedGaps.inner.get(axis).toDouble()
        let count = CGFloat(run.count)
        let each = (rect.getDimension(axis) - (count - 1) * gap) / count

        if run.count > 1 && each < Double(config.stage.sideMinSize) {
            try await layoutAccordion(run, in: rect, along: axis, virtual: virtual, context)
            return
        }

        let virtualEach = virtual.getDimension(axis) / count
        for (i, child) in run.enumerated() {
            let physicalRect = rect.slice(
                along: axis,
                from: rect.start(along: axis) + CGFloat(i) * (each + gap),
                size: each,
            )
            try await child.layoutRecursive(
                physicalRect.topLeftCorner,
                width: physicalRect.width,
                height: physicalRect.height,
                virtual: virtual.slice(
                    along: axis,
                    from: virtual.start(along: axis) + CGFloat(i) * virtualEach,
                    size: virtualEach,
                ),
                context,
            )
        }
    }
}

extension Rect {
    fileprivate func start(along axis: Orientation) -> CGFloat { axis == .h ? topLeftX : topLeftY }

    /// The rect narrowed along `axis` to `[start, start + size)`, untouched on the other axis
    fileprivate func slice(along axis: Orientation, from start: CGFloat, size: CGFloat) -> Rect {
        switch axis {
            case .h: Rect(topLeftX: start, topLeftY: topLeftY, width: size, height: height)
            case .v: Rect(topLeftX: topLeftX, topLeftY: start, width: width, height: size)
        }
    }
}
