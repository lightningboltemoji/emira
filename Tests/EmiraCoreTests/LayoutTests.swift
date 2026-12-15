import Foundation
import Testing
@testable import EmiraCore

@Suite struct LayoutTests {

    private let w10 = WindowId(10), w20 = WindowId(20), w21 = WindowId(21)
    private let w30 = WindowId(30), w40 = WindowId(40)

    // Each test that mints seeds its own `ColumnAllocator(next: 5)`, past `fourColumns`' ids 1–4.

    // Four ⅓ columns of 300 pt with no gaps: content 1200 in a 900 viewport.
    private let metrics = LayoutMetrics(
        workingArea: Rect(x: 0, y: 0, width: 900, height: 600),
        widthPresets: PresetCycle([.proportion(1.0 / 3.0)]),
        columnGap: 0, windowGap: 0)

    // col0 [0,300)  col1 [300,600)  col2 [600,900)  col3 [900,1200)
    private func fourColumns() -> Layout {
        Layout(columns: [
            ColumnLayout(id: ColumnId(1), windowIds: [w10]),
            ColumnLayout(id: ColumnId(2), windowIds: [w20, w21]),
            ColumnLayout(id: ColumnId(3), windowIds: [w30]),
            ColumnLayout(id: ColumnId(4), windowIds: [w40]),
        ])
    }

    // reconcile — the World→Layout membership bridge

    @Test func reconcileAppendsNewcomersAsSingleWindowColumns() {
        var ids = ColumnAllocator(next: 5)
        var layout = Layout()
        layout.reconcile(tiledWindowIds: [w10, w20, w30], columnIds: &ids)
        #expect(layout.columns.count == 3)
        #expect(layout.columns.map(\.windowIds) == [[w10], [w20], [w30]])
        #expect(layout.allWindowIds == [w10, w20, w30])
    }

    @Test func reconcileDropsDepartedWindowsAndEmptyColumns() {
        var ids = ColumnAllocator(next: 5)
        var layout = Layout()
        layout.reconcile(tiledWindowIds: [w10, w20, w30], columnIds: &ids)
        let idOfW20Column = layout.columns[1].id
        layout.reconcile(tiledWindowIds: [w10, w30], columnIds: &ids)
        #expect(layout.columns.map(\.windowIds) == [[w10], [w30]])
        #expect(layout.columnIndex(withId: idOfW20Column) == nil)
    }

    @Test func reconcilePreservesExistingColumnIdentityAndArrangement() {
        var ids = ColumnAllocator(next: 5)
        var layout = Layout(columns: [ColumnLayout(id: ColumnId(7), windowIds: [w20, w21])])
        layout.reconcile(tiledWindowIds: [w20, w21, w40], columnIds: &ids)
        #expect(layout.columns[0].id == ColumnId(7))
        #expect(layout.columns[0].windowIds == [w20, w21])
        #expect(layout.columns[1].windowIds == [w40])
        #expect(layout.columns[1].id != ColumnId(7))
    }

    @Test func reconcileIsIdempotentForAnUnchangedSet() {
        var ids = ColumnAllocator(next: 5)
        var layout = Layout()
        layout.reconcile(tiledWindowIds: [w10, w20], columnIds: &ids)
        let before = layout.columns
        layout.reconcile(tiledWindowIds: [w10, w20], columnIds: &ids)
        #expect(layout.columns == before)
    }

    // structural mutation — the strip's editing primitives

    @Test func movingAColumnOneSlotRightSwapsItWithItsNeighbour() {
        var layout = fourColumns()
        let edit = layout.moveColumn(ColumnId(2), to: 2)
        #expect(edit.moved)
        #expect(edit.destroyedColumn == nil)
        #expect(layout.columns.map(\.id) == [ColumnId(1), ColumnId(3), ColumnId(2), ColumnId(4)])
        #expect(layout.allWindowIds == [w10, w30, w20, w21, w40])
        #expect(layout.targetFrames(scrollOffset: 0, metrics: metrics)[w30]
                == Rect(x: 300, y: 0, width: 300, height: 600))
    }

    @Test func movingAColumnOneSlotLeftSwapsItWithItsNeighbour() {
        var layout = fourColumns()
        #expect(layout.moveColumn(ColumnId(3), to: 1).moved)
        #expect(layout.columns.map(\.id) == [ColumnId(1), ColumnId(3), ColumnId(2), ColumnId(4)])
    }

    /// The clamp has to land on `count - 1` and then be compared against the source index — clamping
    /// to `count` instead turns an edge press into a silent identity move that still reports `moved`.
    @Test func movingAColumnPastEitherEndOfTheStripIsANoOp() {
        var layout = fourColumns()
        let before = layout
        #expect(layout.moveColumn(ColumnId(1), to: -1) == .none)   // already leftmost
        #expect(layout.moveColumn(ColumnId(4), to: 4) == .none)    // already rightmost
        #expect(layout == before)
    }

    @Test func movingAnUnknownColumnIsANoOp() {
        var layout = fourColumns()
        let before = layout
        #expect(layout.moveColumn(ColumnId(99), to: 0) == .none)
        #expect(layout == before)
    }

    @Test func aReorderedColumnKeepsItsIdItsStackAndItsWidthPreset() {
        var layout = fourColumns()
        layout.setWidthPreset(3, ofColumn: ColumnId(2))
        layout.moveColumn(ColumnId(2), to: 0)
        let moved = layout.columns[0]
        #expect(moved.id == ColumnId(2))                      // identity animation keys on this
        #expect(moved.windowIds == [w20, w21])
        #expect(moved.widthPreset == 3)
    }

    @Test func movingAWindowDownItsColumnSwapsItWithTheWindowBelow() {
        var layout = fourColumns()
        #expect(layout.moveWindowWithinColumn(w20, to: 1).moved)
        #expect(layout.columns[1].windowIds == [w21, w20])
        let frames = layout.targetFrames(scrollOffset: 0, metrics: metrics)
        #expect(frames[w21] == Rect(x: 300, y: 0, width: 300, height: 300))
        #expect(frames[w20] == Rect(x: 300, y: 300, width: 300, height: 300))
    }

    @Test func movingAWindowPastTheTopOrBottomOfItsStackIsANoOp() {
        var layout = fourColumns()
        let before = layout
        #expect(layout.moveWindowWithinColumn(w20, to: -1) == .none)   // already the top
        #expect(layout.moveWindowWithinColumn(w21, to: 2) == .none)    // already the bottom
        #expect(layout == before)
    }

    @Test func movingAWindowWithinItsColumnNeverChangesColumnMembership() {
        var layout = fourColumns()
        layout.moveWindowWithinColumn(w20, to: 1)
        #expect(layout.columns.count == 4)
        #expect(layout.columnIndex(ofWindow: w20) == 1)
        #expect(layout.columnIndex(ofWindow: w21) == 1)
    }

    @Test func movingAnUnknownWindowWithinAColumnIsANoOp() {
        var layout = fourColumns()
        let before = layout
        #expect(layout.moveWindowWithinColumn(WindowId(999), to: 0) == .none)
        #expect(layout == before)
    }

    @Test func extractingAStackedWindowMintsANewSingleWindowColumnAtTheGivenIndex() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        let edit = layout.extract(window: w21, toNewColumnAt: 2, columnIds: &ids)
        #expect(edit.moved)
        #expect(edit.destroyedColumn == nil)
        #expect(layout.columns.count == 5)
        #expect(layout.columns[1].windowIds == [w20])
        #expect(layout.columns[2].windowIds == [w21])
        #expect(layout.columns[2].id == ColumnId(5))
    }

    @Test func extractingLeftAndExtractingRightDifferByOneIndex() {
        var ids = ColumnAllocator(next: 5)
        var left = fourColumns(), right = fourColumns()
        left.extract(window: w21, toNewColumnAt: 1, columnIds: &ids)           // source sits at index 1 → land before it
        right.extract(window: w21, toNewColumnAt: 2, columnIds: &ids)          // → land after it
        #expect(left.columns.map(\.windowIds) == [[w10], [w21], [w20], [w30], [w40]])
        #expect(right.columns.map(\.windowIds) == [[w10], [w20], [w21], [w30], [w40]])
    }

    /// A destroy-and-remint would compare equal by arrangement under a new `ColumnId`, which
    /// `Motion.columnWidths` and the cover's animation key on.
    @Test func extractingAWindowAlreadyAloneInItsColumnIsANoOp() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        let before = layout
        #expect(layout.extract(window: w10, toNewColumnAt: 3, columnIds: &ids) == .none)
        #expect(layout == before)
    }

    @Test func anExtractedColumnInheritsTheWidthPresetItLeft() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        layout.setWidthPreset(1, ofColumn: ColumnId(2))
        layout.extract(window: w21, toNewColumnAt: 2, columnIds: &ids)
        #expect(layout.columns[2].widthPreset == 1)
        // With one preset in the cycle both would still be 300.
        let m = LayoutMetrics(workingArea: Rect(x: 0, y: 0, width: 900, height: 600),
                              widthPresets: PresetCycle([.proportion(1.0 / 3.0), .proportion(2.0 / 3.0)]),
                              columnGap: 0, windowGap: 0)
        #expect(layout.strip(metrics: m).columnWidths[1] == 600)   // source: ⅔ of 900
        #expect(layout.strip(metrics: m).columnWidths[2] == 600)
    }

    /// Otherwise an expel would snap a grown column back onto the ladder.
    @Test func anExtractedColumnInheritsTheWidthOverrideItLeft() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        layout.setWidthOverride(.fixed(420), ofColumn: ColumnId(2))
        layout.extract(window: w21, toNewColumnAt: 2, columnIds: &ids)
        #expect(layout.columns[1].widthOverride == .fixed(420))
        #expect(layout.columns[2].widthOverride == .fixed(420))
        #expect(layout.strip(metrics: metrics).columnWidths[1] == 420)
        #expect(layout.strip(metrics: metrics).columnWidths[2] == 420)
    }

    @Test func aWidthOverrideSupersedesThePresetUntilTheLadderIsResumed() {
        var layout = fourColumns()
        let m = LayoutMetrics(workingArea: Rect(x: 0, y: 0, width: 900, height: 600),
                              widthPresets: PresetCycle([.proportion(1.0 / 3.0), .proportion(2.0 / 3.0)]),
                              columnGap: 0, windowGap: 0)
        #expect(layout.strip(metrics: m).columnWidths[0] == 300)

        layout.setWidthOverride(.proportion(0.5), ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths[0] == 450)
        layout.setWidthOverride(.fixed(250), ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths[0] == 250)

        layout.setWidthPreset(1, ofColumn: ColumnId(1))
        #expect(layout.columns[0].widthOverride == nil)
        #expect(layout.strip(metrics: m).columnWidths[0] == 600)
    }

    @Test func fullscreenShadowsTheWidthUnderneathAndUncoversItExactly() {
        var layout = fourColumns()
        let m = LayoutMetrics(workingArea: Rect(x: 0, y: 0, width: 900, height: 600),
                              widthPresets: PresetCycle([.proportion(1.0 / 3.0), .proportion(2.0 / 3.0)]),
                              columnGap: 0, windowGap: 0)

        // Over a ladder rung.
        layout.setWidthPreset(1, ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths[0] == 600)
        layout.setFullscreen(.plain, ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths[0] == 900)
        layout.setFullscreen(nil, ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths[0] == 600)
        #expect(layout.columns[0].widthPreset == 1)

        // Over a `grow`n override.
        layout.setWidthOverride(.fixed(250), ofColumn: ColumnId(1))
        layout.setFullscreen(.plain, ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths[0] == 900)
        #expect(layout.columns[0].widthOverride == .fixed(250))
        layout.setFullscreen(nil, ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths[0] == 250)
    }

    /// Left shadowed, a width the user asked for would be an invisible number.
    @Test func anExplicitWidthIntentClearsFullscreen() {
        for setIntent in [{ (l: inout Layout) in l.setWidthPreset(1, ofColumn: ColumnId(1)) },
                          { (l: inout Layout) in l.setWidthOverride(.fixed(250), ofColumn: ColumnId(1)) }] {
            var layout = fourColumns()
            layout.setFullscreen(.plain, ofColumn: ColumnId(1))
            setIntent(&layout)
            #expect(!layout.columns[0].isFullscreen)
        }
    }

    @Test func anExtractedColumnInheritsFullscreen() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        layout.setFullscreen(.plain, ofColumn: ColumnId(2))
        layout.extract(window: w21, toNewColumnAt: 2, columnIds: &ids)
        #expect(layout.columns[1].isFullscreen)
        #expect(layout.columns[2].isFullscreen)
    }

    @Test func settingFullscreenOnAnUnknownColumnIsANoOp() {
        var layout = fourColumns()
        let before = layout
        layout.setFullscreen(.plain, ofColumn: ColumnId(99))
        #expect(layout == before)
    }

    @Test func extractingClampsAnOutOfRangeIndexToTheEndsOfTheStrip() {
        var ids = ColumnAllocator(next: 5)
        var low = fourColumns(), high = fourColumns()
        low.extract(window: w21, toNewColumnAt: -5, columnIds: &ids)
        high.extract(window: w21, toNewColumnAt: 99, columnIds: &ids)
        #expect(low.columns.first?.windowIds == [w21])
        #expect(high.columns.last?.windowIds == [w21])
    }

    /// Index 0 is an ordinary place on an unbounded strip.
    @Test func extractingAtTheStripOriginStillCreatesTheColumn() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        #expect(layout.extract(window: w21, toNewColumnAt: 0, columnIds: &ids).moved)
        #expect(layout.columns[0].windowIds == [w21])
        #expect(layout.columns.count == 5)
    }

    @Test func mergingAWindowIntoAnotherColumnInsertsItAtTheGivenRow() {
        var top = fourColumns(), bottom = fourColumns()
        top.move(window: w10, toColumn: ColumnId(2), at: 0)
        bottom.move(window: w10, toColumn: ColumnId(2), at: 2)
        #expect(top.columns[0].windowIds == [w10, w20, w21])      // col1 became index 0 on the drop
        #expect(bottom.columns[0].windowIds == [w20, w21, w10])
    }

    @Test func mergingTheLastWindowOutOfAColumnDestroysItAndReportsTheId() {
        var layout = fourColumns()
        let edit = layout.move(window: w10, toColumn: ColumnId(2), at: 0)
        #expect(edit.moved)
        #expect(edit.destroyedColumn == ColumnId(1))
        #expect(layout.columnIndex(withId: ColumnId(1)) == nil)
        #expect(layout.columns.count == 3)
    }

    @Test func mergingAWindowOutOfAStackLeavesItsColumnAliveAndDestroysNothing() {
        var layout = fourColumns()
        let edit = layout.move(window: w21, toColumn: ColumnId(3), at: 0)
        #expect(edit.destroyedColumn == nil)
        #expect(layout.columns[1].windowIds == [w20])
        #expect(layout.columns[2].windowIds == [w21, w30])
    }

    /// A same-column reposition is `moveWindowWithinColumn`'s job. Handling it here would have to
    /// special-case a removal that empties the very column it is inserting into.
    @Test func mergingIntoTheWindowsOwnColumnIsANoOp() {
        var layout = fourColumns()
        let before = layout
        #expect(layout.move(window: w20, toColumn: ColumnId(2), at: 1) == .none)
        #expect(layout == before)
    }

    @Test func mergingAnUnknownWindowOrAnUnknownTargetIsANoOp() {
        var layout = fourColumns()
        let before = layout
        #expect(layout.move(window: WindowId(999), toColumn: ColumnId(2), at: 0) == .none)
        #expect(layout.move(window: w10, toColumn: ColumnId(99), at: 0) == .none)
        #expect(layout == before)
    }

    @Test func aRowPastTheEndOfTheTargetStackAppendsAtTheBottom() {
        var layout = fourColumns()
        layout.move(window: w10, toColumn: ColumnId(2), at: 99)
        #expect(layout.columns[0].windowIds == [w20, w21, w10])
    }

    /// Destroying w10's column shifts every column right of it one place left, so the destination
    /// must be resolved after the removal.
    @Test func aMergeThatDestroysAColumnDoesNotShiftTheTargetOutFromUnderIt() {
        var layout = fourColumns()
        layout.move(window: w10, toColumn: ColumnId(4), at: 1)
        let target = try! #require(layout.columnIndex(withId: ColumnId(4)))
        #expect(layout.columns[target].windowIds == [w40, w10])
        #expect(layout.columnIndex(ofWindow: w10) == target)
    }

    // structural invariants — tests whose subject is an absence

    /// Checked after every step, since a mutator that breaks one does it transiently.
    @Test func noStructuralMutationEverBreaksTheStripsInvariants() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        let all = Set(layout.allWindowIds)
        func check(_ step: String) {
            #expect(layout.columns.allSatisfy { !$0.windowIds.isEmpty }, "empty column after \(step)")
            #expect(Set(layout.allWindowIds) == all, "window lost after \(step)")
            #expect(layout.allWindowIds.count == all.count, "window duplicated after \(step)")
        }
        layout.moveColumn(ColumnId(2), to: 0);                          check("moveColumn")
        layout.extract(window: w21, toNewColumnAt: 0, columnIds: &ids);                  check("extract left")
        layout.move(window: w21, toColumn: ColumnId(1), at: 0);         check("merge")
        layout.moveWindowWithinColumn(w21, to: 1);                      check("reorder")
        layout.move(window: w30, toColumn: ColumnId(4), at: 0);         check("merge onto w40")
        layout.extract(window: w30, toNewColumnAt: 99, columnIds: &ids);                 check("extract right")
        layout.moveColumn(ColumnId(4), to: 0);                          check("moveColumn again")
        layout.move(window: w10, toColumn: ColumnId(2), at: 0);         check("merge alone")
    }

    /// Every handler reconciles at its top from `World.tiledWindowIds`, which is in id order, so an
    /// arrangement `reconcile` undid would be a command that does nothing.
    @Test func aStructuralMutationSurvivesTheNextReconcile() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        layout.extract(window: w21, toNewColumnAt: 0, columnIds: &ids)
        layout.moveColumn(ColumnId(1), to: 3)
        let arranged = layout
        layout.reconcile(tiledWindowIds: [w10, w20, w21, w30, w40], columnIds: &ids)
        #expect(layout == arranged)
    }

    @Test func columnIdsAreNeverReusedAfterAColumnIsDestroyed() {
        var ids = ColumnAllocator(next: 5)
        var layout = fourColumns()
        var seen = Set(layout.columns.map(\.id))
        layout.extract(window: w21, toNewColumnAt: 4, columnIds: &ids)                 // mints 5
        seen.formUnion(layout.columns.map(\.id))
        let born = try! #require(layout.columnIndex(ofWindow: w21))
        let dead = layout.columns[born].id
        #expect(layout.move(window: w21, toColumn: ColumnId(3), at: 0).destroyedColumn == dead)
        layout.extract(window: w21, toNewColumnAt: 0, columnIds: &ids)                 // mints again, must not reuse
        let reborn = try! #require(layout.columns.first?.id)
        #expect(reborn == ColumnId(6))
        #expect(!seen.contains(reborn))
    }

    // targetFrames — tiled placement + off-viewport parking

    @Test func targetFramesTilesVisibleColumnsAndParksTheRest() {
        // scrollOffset 0, viewport [0,900): col0/1/2 visible, col3 [900,1200) parked.
        let frames = fourColumns().targetFrames(scrollOffset: 0, metrics: metrics)
        #expect(frames[w10] == Rect(x: 0, y: 0, width: 300, height: 600))
        #expect(frames[w20] == Rect(x: 300, y: 0, width: 300, height: 300))
        #expect(frames[w21] == Rect(x: 300, y: 300, width: 300, height: 300))
        #expect(frames[w30] == Rect(x: 600, y: 0, width: 300, height: 600))
        // col3 parked: ordinal 0, size 300×600 → a nub in the bottom-right corner, x = 900 − 1 and
        // y = 600 − 40, the rest of it off the display's right and bottom.
        #expect(frames[w40] == Rect(x: 899, y: 560, width: 300, height: 600))
        #expect(frames.count == 5)
    }

    @Test func targetFramesPullTheStripIntoViewOnScroll() {
        // Viewport [300,1200): col0 parks, and col1–3 slide left by 300.
        let frames = fourColumns().targetFrames(scrollOffset: 300, metrics: metrics)
        #expect(frames[w20] == Rect(x: 0, y: 0, width: 300, height: 300))
        #expect(frames[w21] == Rect(x: 0, y: 300, width: 300, height: 300))
        #expect(frames[w30] == Rect(x: 300, y: 0, width: 300, height: 600))
        #expect(frames[w40] == Rect(x: 600, y: 0, width: 300, height: 600))
        // Parked at ordinal 0, whichever side it left by.
        #expect(frames[w10] == Rect(x: 899, y: 560, width: 300, height: 600))
    }

    @Test func targetFramesHonorTheWorkingAreaOriginAndGaps() {
        let m = LayoutMetrics(
            workingArea: Rect(x: 100, y: 25, width: 900, height: 620),
            widthPresets: PresetCycle([.proportion(1.0 / 3.0)]),
            columnGap: 10, windowGap: 20)
        let layout = Layout(columns: [
            ColumnLayout(id: ColumnId(1), windowIds: [w10]),
            ColumnLayout(id: ColumnId(2), windowIds: [w20, w21]),
        ])
        let frames = layout.targetFrames(scrollOffset: 0, metrics: m)
        // Three of these and the two gaps between them fill the 900 exactly.
        let third = (900.0 + 10) / 3 - 10
        // Written in whole points, the only frames AX stores.
        #expect(frames[w10] == Rect(x: 100, y: 25, width: third, height: 620).rounded())
        // Two windows split (620 − 20)/2 = 300.
        #expect(frames[w20] == Rect(x: 100 + third + 10, y: 25, width: third, height: 300).rounded())
        #expect(frames[w21] == Rect(x: 100 + third + 10, y: 345, width: third, height: 300).rounded())
    }

    @Test func targetFramesParkOrdinalsAreUniqueSoParkedFramesDontCollide() {
        let frames = fourColumns().targetFrames(scrollOffset: 900, metrics: metrics)  // viewport [900,1200)
        let parked = [frames[w10], frames[w20], frames[w21], frames[w30]].compactMap { $0 }
        let origins = Set(parked.map { "\($0.minX),\($0.minY)" })
        #expect(origins.count == parked.count)
        #expect(frames[w40] == Rect(x: 0, y: 0, width: 300, height: 600))
    }

    @Test func emptyLayoutProducesNoFrames() {
        #expect(Layout().targetFrames(scrollOffset: 0, metrics: metrics).isEmpty)
    }

    // naturalFrames — the un-parked, presentation-plane positions

    @Test func naturalFramesAgreeWithTiledPlacementForOnViewColumns() {
        // So the cross-fade lands pixel on pixel for everything on screen.
        let layout = fourColumns()
        let natural = layout.naturalFrames(scrollOffset: 0, metrics: metrics)
        let tiled = layout.targetFrames(scrollOffset: 0, metrics: metrics)
        for id in [w10, w20, w21, w30] { #expect(natural[id] == tiled[id]) }
        #expect(natural.count == 5)
    }

    @Test func naturalFramesSlideOffViewColumnsOffScreenInsteadOfParking() {
        // The layer slides off the edge while the real window parks.
        let layout = fourColumns()
        let natural = layout.naturalFrames(scrollOffset: 0, metrics: metrics)
        let tiled = layout.targetFrames(scrollOffset: 0, metrics: metrics)
        #expect(natural[w40] == Rect(x: 900, y: 0, width: 300, height: 600))
        #expect(tiled[w40] == Rect(x: 899, y: 560, width: 300, height: 600))
        #expect(natural[w40] != tiled[w40])
    }

    // size corrections — a column built around what the window actually is

    /// `wanted` defaults to the question the fixture asks a lone window: 300 × 600.
    private func corrected(_ id: WindowId, wanted: Size = Size(width: 300, height: 600),
                           actual: Size) -> LayoutMetrics {
        var m = metrics
        m.corrections = [id: SizeCorrection(wanted: wanted, actual: actual)]
        return m
    }

    @Test func aColumnWidensToTheAnswerItsWindowGave() {
        let frames = fourColumns().targetFrames(
            scrollOffset: 0, metrics: corrected(w10, actual: Size(width: 400, height: 600)))
        #expect(frames[w10] == Rect(x: 0, y: 0, width: 400, height: 600))
        #expect(frames[w20] == Rect(x: 400, y: 0, width: 300, height: 300))
        #expect(frames[w30] == Rect(x: 700, y: 0, width: 300, height: 600))
    }

    @Test func anAnswerToADifferentQuestionIsIgnored() {
        let stale = corrected(w10, wanted: Size(width: 450, height: 600),
                              actual: Size(width: 500, height: 600))
        #expect(fourColumns().targetFrames(scrollOffset: 0, metrics: stale)[w10]
                == Rect(x: 0, y: 0, width: 300, height: 600))
    }

    @Test func aNarrowerAnswerNarrowsTheColumnAndTheStripClosesUp() {
        // An under-filled column's shortfall would be phantom desktop that scrolling, parking and the
        // sweep all treat as content.
        let narrow = corrected(w10, actual: Size(width: 292, height: 600))
        let frames = fourColumns().targetFrames(scrollOffset: 0, metrics: narrow)
        #expect(frames[w10] == Rect(x: 0, y: 0, width: 292, height: 600))
        #expect(frames[w20] == Rect(x: 292, y: 0, width: 300, height: 300))
        #expect(frames[w30] == Rect(x: 592, y: 0, width: 300, height: 600))
    }

    @Test func aNarrowerAnswerToADifferentQuestionIsIgnored() {
        let stale = corrected(w10, wanted: Size(width: 450, height: 600),
                              actual: Size(width: 292, height: 600))
        #expect(fourColumns().targetFrames(scrollOffset: 0, metrics: stale)[w10]
                == Rect(x: 0, y: 0, width: 300, height: 600))
    }

    /// Why `max` and not `min`: w21 has never been asked, and may well fill the column.
    @Test func aColumnWhoseOtherWindowMayStillFillItKeepsItsWidth() {
        let narrow = corrected(w20, actual: Size(width: 240, height: 300))
        #expect(fourColumns().strip(metrics: narrow).columnWidths[1] == 300)
    }

    @Test func aColumnIsNeverWidenedPastTheViewport() {
        // Two stacked windows on different quantization grids can chase each other a few points at a
        // time.
        let huge = corrected(w10, actual: Size(width: 5000, height: 600))
        #expect(fourColumns().targetFrames(scrollOffset: 0, metrics: huge)[w10]
                == Rect(x: 0, y: 0, width: 900, height: 600))
    }

    @Test func aTallerAnswerFloorsTheWindowAndItsStackmateRedivides() {
        var m = metrics
        m.corrections = [w20: SizeCorrection(wanted: Size(width: 300, height: 300),
                                             actual: Size(width: 300, height: 400))]
        let frames = fourColumns().targetFrames(scrollOffset: 0, metrics: m)
        #expect(frames[w20] == Rect(x: 300, y: 0, width: 300, height: 400))
        #expect(frames[w21] == Rect(x: 300, y: 400, width: 300, height: 200))
    }

    @Test func correctionsReachTheSweepAndTheScrollTargetsToo() {
        // Widening col0 by 400 pushes col3 to [1300,1600), so the reveal moves by 400 and col2 leaves
        // the viewport.
        let layout = fourColumns()
        let wide = corrected(w10, actual: Size(width: 700, height: 600))
        #expect(layout.scrollOffsetToReveal(window: w40, from: 0, metrics: metrics) == 300)
        #expect(layout.scrollOffsetToReveal(window: w40, from: 0, metrics: wide) == 700)
        #expect(layout.visibleWindowIds(scrollOffset: 0, metrics: wide) == [w10, w20, w21])
    }

    @Test func naturalFramesAndTargetFramesAgreeUnderACorrection() {
        let wide = corrected(w10, actual: Size(width: 400, height: 600))
        let layout = fourColumns()
        let natural = layout.naturalFrames(scrollOffset: 0, metrics: wide)
        let tiled = layout.targetFrames(scrollOffset: 0, metrics: wide)
        for id in [w10, w20, w21, w30] { #expect(natural[id] == tiled[id]) }
    }

    @Test func theUncorrectedSizeIsTheQuestionACorrectionAnswers() {
        // Including while a correction is in force, or the record would re-derive itself against its
        // own effect and ratchet.
        let layout = fourColumns()
        #expect(layout.uncorrectedSize(of: w10, metrics: metrics) == Size(width: 300, height: 600))
        #expect(layout.uncorrectedSize(of: w20, metrics: metrics) == Size(width: 300, height: 300))
        let wide = corrected(w10, actual: Size(width: 400, height: 600))
        #expect(layout.uncorrectedSize(of: w10, metrics: wide) == Size(width: 300, height: 600))
        #expect(layout.uncorrectedSize(of: WindowId(999), metrics: metrics) == nil)
    }

    @Test func resolvedWidthByIdIsTheNumberACycleAnimatesTo() {
        let layout = fourColumns()
        let wide = corrected(w10, actual: Size(width: 400, height: 600))
        #expect(layout.resolvedWidth(ofColumn: ColumnId(1), metrics: metrics) == 300)
        #expect(layout.resolvedWidth(ofColumn: ColumnId(1), metrics: wide) == 400)
        #expect(layout.resolvedWidth(ofColumn: ColumnId(99), metrics: metrics) == nil)
    }

    // visibility + scroll targets

    @Test func visibleWindowIdsAreTheOnScreenColumnsInLayoutOrder() {
        #expect(fourColumns().visibleWindowIds(scrollOffset: 0, metrics: metrics) == [w10, w20, w21, w30])
    }

    @Test func aFullScreenMemberKeepsItsWidthAndIsLeftOutOfEveryQuery() {
        let layout = fourColumns()
        var away = metrics
        away.fullScreen = [w21, w40]
        #expect(layout.naturalFrames(scrollOffset: 0, metrics: away)
                == layout.naturalFrames(scrollOffset: 0, metrics: metrics))
        let placed = layout.targetFrames(scrollOffset: 0, metrics: metrics)
        let kept = layout.targetFrames(scrollOffset: 0, metrics: away)
        #expect(kept[w21] == nil && kept[w40] == nil)
        #expect(kept[w10] == placed[w10] && kept[w20] == placed[w20] && kept[w30] == placed[w30])
        #expect(layout.visibleWindowIds(scrollOffset: 0, metrics: away) == [w10, w20, w30])
        #expect(layout.sweptWindowIds(from: 0, to: 300, metrics: away) == [w10, w20, w30])
        var cursor = 0
        #expect(layout.parkedFrames(metrics: away, parkingFrom: &cursor).keys.sorted() == [w10, w20, w30])
    }

    /// A 300-wide viewport over four 300-wide columns, so a 0 → 900 scroll crosses cols 1–2 on screen
    /// at neither endpoint.
    @Test func sweptWindowIdsIncludeColumnsCrossedInTheMiddleOfTheScroll() {
        let narrow = LayoutMetrics(workingArea: Rect(x: 0, y: 0, width: 300, height: 600),
                                   widthPresets: PresetCycle([.proportion(1.0)]),
                                   columnGap: 0, windowGap: 0)
        let layout = fourColumns()

        #expect(layout.visibleWindowIds(scrollOffset: 0, metrics: narrow) == [w10])
        #expect(layout.visibleWindowIds(scrollOffset: 900, metrics: narrow) == [w40])
        #expect(layout.sweptWindowIds(from: 0, to: 900, metrics: narrow) == [w10, w20, w21, w30, w40])
    }

    /// The one arrangement where float residue between `maxOffset` and the neighbour's right edge
    /// decides tile or park. Real geometry, since the residue depends on the exact bits: 1760 of
    /// content, whose ⅓ no binary fraction holds.
    @Test(arguments: [true, false])
    func aFullWidthColumnLeavesNoSliverOfItsNeighbourOnScreen(viaFullscreenFlag: Bool) {
        let m = LayoutMetrics(workingArea: Rect(x: 0, y: 39, width: 1800, height: 1130),
                              columnGap: 20, windowGap: 20,
                              outerGaps: EdgeInsets(top: 8, left: 20, bottom: 20, right: 20))
        let layout = Layout(columns: [
            ColumnLayout(id: ColumnId(1), windowIds: [w10], widthPreset: 0),          // ⅓ of 1760
            ColumnLayout(id: ColumnId(2), windowIds: [w20],
                         widthOverride: viaFullscreenFlag ? nil : .proportion(1.0),
                         fullscreen: viaFullscreenFlag ? .plain : nil),
        ])

        let offset = layout.scrollOffsetToReveal(window: w20, from: 0, metrics: m) ?? 0
        #expect(layout.visibleWindowIds(scrollOffset: offset, metrics: m) == [w20])
        // Parked, rather than asking AX for an unplaceable frame.
        let frames = layout.targetFrames(scrollOffset: offset, metrics: m)
        #expect(frames[w10]?.minX ?? 0 > m.workingArea.maxX - 2)
    }

    @Test func sweptWindowIdsAreDirectionAgnostic() {
        let layout = fourColumns()
        #expect(layout.sweptWindowIds(from: 300, to: 0, metrics: metrics)
                == layout.sweptWindowIds(from: 0, to: 300, metrics: metrics))
    }

    @Test func sweptWindowIdsCarryAShoulderPastEachEndOfTheSweep() {
        let layout = fourColumns()
        #expect(layout.visibleWindowIds(scrollOffset: 0, metrics: metrics) == [w10, w20, w21, w30])
        #expect(layout.sweptWindowIds(from: 0, to: 0, metrics: metrics) == [w10, w20, w21, w30, w40])
        #expect(layout.visibleWindowIds(scrollOffset: 300, metrics: metrics) == [w20, w21, w30, w40])
        #expect(layout.sweptWindowIds(from: 300, to: 300, metrics: metrics) == [w10, w20, w21, w30, w40])
    }

    @Test func aShoulderStopsAtTheEndsOfTheStrip() {
        let layout = fourColumns()
        #expect(layout.sweptWindowIds(from: 0, to: 1200, metrics: metrics)
                == [w10, w20, w21, w30, w40])
        #expect(Layout().sweptWindowIds(from: 0, to: 300, metrics: metrics).isEmpty)
    }

    @Test func scrollOffsetToRevealPullsAnOffViewColumnIntoView() {
        // w40 is in col3 [900,1200); from offset 0 in a 900 viewport, reveal scrolls to 1200−900=300.
        #expect(fourColumns().scrollOffsetToReveal(window: w40, from: 0, metrics: metrics) == 300)
        #expect(fourColumns().scrollOffsetToReveal(window: w10, from: 0, metrics: metrics) == 0)
    }

    @Test func scrollOffsetToCenterCentersTheWindowsColumn() {
        // col3 spans [900,1200), mid 1050; a 900 viewport centers at 1050 − 450 = 600.
        #expect(fourColumns().scrollOffsetToCenter(window: w40, metrics: metrics) == 600)
    }

    @Test func scrollTargetsAreNilForAWindowNotOnTheStrip() {
        let unknown = WindowId(999)
        #expect(fourColumns().scrollOffsetToReveal(window: unknown, from: 0, metrics: metrics) == nil)
        #expect(fourColumns().scrollOffsetToCenter(window: unknown, metrics: metrics) == nil)
    }

    // width presets + membership

    @Test func setWidthPresetChangesResolvedColumnWidth() {
        var layout = Layout(columns: [ColumnLayout(id: ColumnId(1), windowIds: [w10])])
        let m = LayoutMetrics(
            workingArea: Rect(x: 0, y: 0, width: 900, height: 600),
            widthPresets: .defaultWidths)             // ⅓, ½, ⅔ → 300, 450, 600
        #expect(layout.strip(metrics: m).columnWidths == [300])
        layout.setWidthPreset(2, ofColumn: ColumnId(1))
        #expect(layout.strip(metrics: m).columnWidths == [600])
        layout.setWidthPreset(0, ofColumn: ColumnId(99))
        #expect(layout.strip(metrics: m).columnWidths == [600])
    }

    // in-flight widths — the presentation plane mid-resize

    @Test func inFlightWidthsOverrideOnlyTheColumnsTheyName() {
        let layout = fourColumns()
        let widths = layout.strip(metrics: metrics, widths: [ColumnId(2): 450]).columnWidths
        #expect(widths == [300, 450, 300, 300])
        // A column that left the layout mid-resize.
        #expect(layout.strip(metrics: metrics, widths: [ColumnId(99): 1]).columnWidths == [300, 300, 300, 300])
        #expect(layout.strip(metrics: metrics).columnWidths == [300, 300, 300, 300])
    }

    @Test func anInFlightWidthGrowsItsColumnAndSlidesEveryColumnToItsRight() {
        let layout = fourColumns()
        let before = layout.naturalFrames(scrollOffset: 0, metrics: metrics)
        let during = layout.naturalFrames(scrollOffset: 0, metrics: metrics, widths: [ColumnId(2): 450])

        #expect(during[w10] == before[w10])
        #expect(during[w20]?.width == 450)
        #expect(during[w21]?.width == 450)
        #expect(during[w20]?.minX == 300)
        #expect(during[w30]?.minX == (before[w30]?.minX ?? 0) + 150)
        #expect(during[w40]?.minX == (before[w40]?.minX ?? 0) + 150)
        #expect(during[w30]?.width == 300)
    }

    @Test func aSettledWidthOverrideIsIndistinguishableFromThePreset() {
        var layout = Layout(columns: [
            ColumnLayout(id: ColumnId(1), windowIds: [w10]),
            ColumnLayout(id: ColumnId(2), windowIds: [w20]),
        ])
        let m = LayoutMetrics(workingArea: Rect(x: 0, y: 0, width: 900, height: 600),
                              widthPresets: .defaultWidths)          // ⅓, ½, ⅔ → 300, 450, 600
        layout.setWidthPreset(1, ofColumn: ColumnId(1))              // ½ = 450, the animator's target
        let arrived = layout.naturalFrames(scrollOffset: 0, metrics: m, widths: [ColumnId(1): 450])
        #expect(arrived == layout.naturalFrames(scrollOffset: 0, metrics: m))
        #expect(arrived[w10] == layout.targetFrames(scrollOffset: 0, metrics: m)[w10])
    }

    @Test func columnIndexOfWindowFindsTheStack() {
        let layout = fourColumns()
        #expect(layout.columnIndex(ofWindow: w21) == 1)
        #expect(layout.columnIndex(ofWindow: w40) == 3)
        #expect(layout.columnIndex(ofWindow: WindowId(999)) == nil)
    }

    @Test func layoutRoundTripsThroughCodable() throws {
        for kind in Layout.Kind.allCases {
            var layout = fourColumns()
            layout.setKind(kind)
            let data = try JSONEncoder().encode(layout)
            let back = try JSONDecoder().decode(Layout.self, from: data)
            #expect(back == layout)
            #expect(back.kind == kind)
        }
    }

    // Total over both kinds

    @Test(arguments: Layout.Kind.allCases)
    func everyGeometryQueryIsTotalOverBothKinds(kind: Layout.Kind) {
        var layout = fourColumns()
        layout.setKind(kind)
        let m = metrics

        for offset in [-500.0, 0, 450, 5_000] {
            let target = layout.targetFrames(scrollOffset: offset, metrics: m)
            let natural = layout.naturalFrames(scrollOffset: offset, metrics: m)
            #expect(Set(target.keys) == Set(layout.allWindowIds))
            #expect(Set(natural.keys) == Set(layout.allWindowIds))
            for id in layout.visibleWindowIds(scrollOffset: offset, metrics: m) {
                #expect(target[id] == natural[id])
            }
            #expect(Set(layout.sweptWindowIds(from: offset, to: 0, metrics: m))
                        .isSubset(of: Set(layout.allWindowIds)))
        }

        var cursor = 0
        #expect(Set(layout.parkedFrames(metrics: m, parkingFrom: &cursor).keys)
                    == Set(layout.allWindowIds))
        #expect(cursor == layout.allWindowIds.count)
    }

    @Test(arguments: Layout.Kind.allCases)
    func anEmptyWorkspaceAnswersEmptyUnderBothKinds(kind: Layout.Kind) {
        let layout = Layout(kind: kind)
        var cursor = 0
        #expect(layout.isEmpty)
        #expect(layout.targetFrames(scrollOffset: 0, metrics: metrics).isEmpty)
        #expect(layout.naturalFrames(scrollOffset: 0, metrics: metrics).isEmpty)
        #expect(layout.parkedFrames(metrics: metrics, parkingFrom: &cursor).isEmpty)
        #expect(layout.visibleWindowIds(scrollOffset: 0, metrics: metrics).isEmpty)
        #expect(layout.sweptWindowIds(from: 0, to: 900, metrics: metrics).isEmpty)
        #expect(layout.scrollOffsetToReveal(window: w10, from: 0, metrics: metrics) == nil)
        #expect(layout.clampScrollOffset(400, metrics: metrics) == 0)
    }

    @Test func aCascadeAnswersEveryScrollTargetWithZero() {
        var layout = fourColumns()
        layout.setKind(.stack)
        #expect(layout.clampScrollOffset(1_234, metrics: metrics) == 0)
        #expect(layout.magnetScrollOffset(nearest: 1_234, metrics: metrics, centered: false) == 0)
        #expect(layout.scrollOffsetToReveal(window: w40, from: 900, metrics: metrics) == 0)
        #expect(layout.scrollOffsetToCenter(window: w40, metrics: metrics) == 0)
        #expect(layout.resizeDetent(ofColumn: ColumnId(1), growing: true, metrics: metrics,
                                    offset: 0, centered: false) == nil)
        // A window that isn't here still answers `nil`.
        #expect(layout.scrollOffsetToReveal(window: WindowId(999), from: 0, metrics: metrics) == nil)
    }
}
