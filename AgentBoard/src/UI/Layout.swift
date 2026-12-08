import CoreGraphics

enum Layout {
    static let referenceScreen = CGSize(width: 960, height: 540)
    static let horizontalInset: CGFloat = 22
    static let verticalInset: CGFloat = 14
    static let maximumWidth: CGFloat = 916
    static let compactWidth: CGFloat = 510
    static let minimumRowHeight: CGFloat = 80
    static let maximumRowHeight: CGFloat = 100
    static let referenceVisibleRows = 4
    static let rowSpacing: CGFloat = 5
    static let headerHeight: CGFloat = 60
    static let footerHeight: CGFloat = 24
    static let sectionSpacing: CGFloat = 8
    static let minimumFrame = CGSize(width: 440, height: 300)

    static func rowCapacity(in viewportHeight: CGFloat) -> Int {
        max(1, Int((viewportHeight + rowSpacing) / (minimumRowHeight + rowSpacing)))
    }

    static func rowHeight(in viewportHeight: CGFloat, visibleRows: Int) -> CGFloat {
        guard visibleRows >= referenceVisibleRows else { return minimumRowHeight }
        let rowSpace = viewportHeight - rowSpacing * CGFloat(visibleRows - 1)
        return min(maximumRowHeight, max(minimumRowHeight, rowSpace / CGFloat(visibleRows)))
    }

    static func retainedEndedCount(_ endedCount: Int, activeCount: Int, rowCapacity: Int) -> Int {
        activeCount >= rowCapacity ? min(1, endedCount) : endedCount
    }
}
