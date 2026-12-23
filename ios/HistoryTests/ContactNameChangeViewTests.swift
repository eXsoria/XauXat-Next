import SwiftUI
import XCTest
@testable import XauXatNext

final class ContactNameChangeViewTests: XCTestCase {
    @MainActor
    func testNoticesFitACompactConversationWithOrWithoutTimeAndAllowLargerText() async {
        if #available(iOS 16, *) {
            let size = CGSize(width: 288, height: 4096)
            let dates: [Date?] = [nil, Date(timeIntervalSince1970: 1_800_000_000)]
            for date in dates {
                let change = ContactNameChange(id: Data(count: 16),
                                               fromName: String(repeating: "A", count: 128),
                                               toName: String(repeating: "🦊", count: 50),
                                               createdAt: date, afterRows: 0)
                var heights: [CGFloat] = []
                for category in [ContentSizeCategory.large, .accessibilityLarge] {
                    let notice = XauContactNameChange(change: change).environment(\.sizeCategory, category)
                    let fit = UIHostingController(rootView: notice).sizeThatFits(in: size)
                    XCTAssertGreaterThan(fit.height, 8)
                    XCTAssertLessThanOrEqual(fit.width, size.width + 1)
                    heights.append(fit.height)
                }
                XCTAssertGreaterThan(heights[1], heights[0])
            }
        }
    }
}
