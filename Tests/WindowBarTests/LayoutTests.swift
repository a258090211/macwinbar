import XCTest
@testable import WindowBar

final class LayoutTests: XCTestCase {
    private let main = Display(frame: CGRect(x: 0, y: 0, width: 1921, height: 1080),
                               visible: CGRect(x: 0, y: 62, width: 1921, height: 988), primaryTop: 1080)

    func testKeepWindowSlotsWhenZOrderChanges() {
        XCTAssertEqual(stableOrder(previous: [1, 2, 3], incoming: [3, 1, 2]), [1, 2, 3])
        XCTAssertEqual(stableOrder(previous: [1, 2, 3], incoming: [4, 3, 2]), [2, 3, 4])
        XCTAssertEqual(stableOrder(previous: [1, 3], incoming: [1, 3, 3, 4]), [1, 3, 4])
        XCTAssertEqual(stableOrder(previous: [1], incoming: []), [])
    }

    func testNumberCollidingTitlesOnlyWithinAnApp() {
        let titles = [TaskTitle(pid: 9, title: "未命名"), TaskTitle(pid: 8, title: "未命名"),
                      TaskTitle(pid: 9, title: "项目"), TaskTitle(pid: 9, title: "未命名")]
        XCTAssertEqual(TaskTitle.distinct(titles), ["1 · 未命名", "未命名", "项目", "2 · 未命名"])
    }

    func testWorkAreaAvoidsMenuBarDockAndTaskbar() {
        XCTAssertEqual(main.bar(width: 801), CGRect(x: 560, y: 70, width: 801, height: 54))
        XCTAssertEqual(main.workArea, CGRect(x: 0, y: 30, width: 1921, height: 926))
        let left = main.target(.left, current: .zero)
        let right = main.target(.right, current: .zero)
        XCTAssertEqual(left.maxX, right.minX)
        XCTAssertEqual(left.union(right), main.workArea)
        XCTAssertEqual(main.flipped(left).minY, main.bar(width: 801).maxY)
        XCTAssertEqual(main.target(.fill, current: .zero), main.workArea)
        XCTAssertEqual(main.target(.center, current: main.frame), main.workArea)
    }

    func testScreensAboveAndLeft() {
        let extra = Display(frame: CGRect(x: -1500, y: 400, width: 1500, height: 1200),
                            visible: CGRect(x: -1440, y: 400, width: 1440, height: 1170), primaryTop: 1080)
        let screens = [main, extra]
        XCTAssertEqual(extra.workArea, CGRect(x: -1440, y: -490, width: 1440, height: 1108))
        XCTAssertEqual(Display.owner(of: CGRect(x: -240, y: -100, width: 360, height: 400), among: screens), 1)
        XCTAssertEqual(Display.owner(of: CGRect(x: -10, y: 50, width: 360, height: 400), among: screens), 0)
        XCTAssertEqual(Display.owner(of: nil, among: screens), 0)
        XCTAssertEqual(Display.owner(of: CGRect(x: 6000, y: 0, width: 10, height: 10), among: screens), 0)
        XCTAssertEqual(extra.flipped(extra.flipped(extra.bar(width: 502))), extra.bar(width: 502))

        var mainWithUUID = main
        mainWithUUID.uuid = "UUID-MAIN"
        var extraWithUUID = extra
        extraWithUUID.uuid = "UUID-EXTRA"
        let identified = [mainWithUUID, extraWithUUID]
        XCTAssertEqual(Display.owner(of: nil, displayUUID: "UUID-EXTRA", among: identified), 1)
        XCTAssertEqual(Display.owner(of: CGRect(x: 0, y: 0, width: 100, height: 100), displayUUID: "uuid-extra", among: identified), 1)
        XCTAssertEqual(Display.owner(of: nil, displayUUID: "Main", among: identified), 0)
    }

    func testFolderIconsLeaveRoomForTitles() {
        let mixed = StripLayout(screenWidth: 1920, preferredWidths: [40, 40, 154, 48, 154, 48, 154],
                                compact: false, permission: false)
        XCTAssertEqual(mixed.widths, [40, 40, 154, 48, 154, 48, 154])
        let all = StripLayout(screenWidth: 620, preferredWidths: [48, 48, 48, 48],
                              compact: false, permission: false)
        XCTAssertEqual(all.widths, [48, 48, 48, 48])
        let compact = StripLayout(screenWidth: 620, preferredWidths: [154, 48, 154],
                                  compact: true, permission: false)
        XCTAssertEqual(compact.widths, [34, 34, 34])
    }

    func testNarrowFolderLayoutFitsEveryVisibleButton() {
        for width in stride(from: 320, through: 2050, by: 13) {
            for compact in [false, true] {
                for count in 1...20 {
                    let folders = Set((0..<count).filter { $0.isMultiple(of: 2) })
                    let layout = StripLayout(screenWidth: CGFloat(width),
                                             preferredWidths: [40, 40] + (0..<count).map { folders.contains($0) ? 48 : 154 },
                                             compact: compact, permission: false)
                    XCTAssertEqual(layout.widths.count + layout.overflow, count + 2)
                    XCTAssertLessThanOrEqual(layout.width, CGFloat(width) - 24)
                    let gaps = max(0, layout.visible - (layout.overflow == 0 ? 1 : 0))
                    let end = layout.taskStart + layout.widths.reduce(0, +) + CGFloat(gaps) * layout.gap
                        + (layout.overflow == 0 ? 0 : StripLayout.more)
                    XCTAssertEqual(end + 13, layout.trailingStart)
                    for (index, size) in layout.widths.enumerated() {
                        if compact { XCTAssertEqual(size, 34) }
                        else if index < 2 { XCTAssertEqual(size, 40) }
                        else if folders.contains(index - 2) { XCTAssertEqual(size, 48) }
                        else { XCTAssertTrue((100...154).contains(size)) }
                    }
                }
            }
        }
    }

    func testFloatingBarFitsAndShrinks() {
        for width in stride(from: 320, through: 2900, by: 43) {
            for compact in [false, true] {
                for pins in [0, 2, 20] {
                    for count in [0, 1, 3, 8, 19, 50] {
                        for permission in [true, false] {
                            let layout = StripLayout(screenWidth: CGFloat(width),
                                                     preferredWidths: Array(repeating: 40, count: pins) + Array(repeating: 196, count: count),
                                                     compact: compact, permission: permission)
                            XCTAssertEqual(layout.visible + layout.overflow, pins + count)
                            XCTAssertLessThanOrEqual(layout.width, CGFloat(width) - 24)
                            XCTAssertTrue(layout.widths.enumerated().allSatisfy { i, w in compact ? w == 34 : (i < pins ? w == 40 : w >= 100) })
                            let end = layout.taskStart + layout.widths.reduce(0, +) + CGFloat(layout.visible) * layout.gap
                                + (layout.overflow > 0 ? StripLayout.more : 0)
                            XCTAssertLessThanOrEqual(end, layout.trailingStart)
                        }
                    }
                }
            }
        }
        let normal = StripLayout(screenWidth: 1920, preferredWidths: [40, 40] + Array(repeating: 196, count: 5), compact: false, permission: false)
        let small = StripLayout(screenWidth: 1920, preferredWidths: [40, 40] + Array(repeating: 196, count: 5), compact: true, permission: false)
        XCTAssertLessThan(small.width, normal.width / 2)
    }
}
