import SwiftUI
import XCTest
@testable import XauXatNext

private struct AliasFieldSample: View {
    @State var text: String
    @FocusState private var focus: Bool
    let issue: ContactAlias.Issue?

    var body: some View {
        XauContactAliasField(text: $text, focus: $focus, saving: false, issue: issue,
                             submit: { XCTFail("Unexpected submit") }, discard: { XCTFail("Unexpected discard") })
            .padding(.horizontal, 16)
    }
}

final class ContactAliasFieldTests: XCTestCase {
    @MainActor
    func testAliasFieldFitsSmallPhonesWithLargeTextAndErrors() async {
        if #available(iOS 16, *) {
            let size = CGSize(width: 320, height: 640)
            for category in [ContentSizeCategory.large, .accessibilityLarge] {
                for alias in ["", "Ana local", String(repeating: "🦊", count: 257)] {
                    let sample = AliasFieldSample(text: alias, issue: alias.utf8.count > 1024 ? .size : nil)
                        .environment(\.sizeCategory, category)
                    let fit = UIHostingController(rootView: sample).sizeThatFits(in: size)
                    XCTAssertGreaterThanOrEqual(fit.height, 44)
                    XCTAssertLessThanOrEqual(fit.height, size.height + 1)
                    XCTAssertLessThanOrEqual(fit.width, size.width + 1)
                }
            }
        }
    }
}
