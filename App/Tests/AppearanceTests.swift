import XCTest
import UIKit

final class AppearanceTests: XCTestCase {
    func testProminentActionsHaveReadableWhiteTextInBothAppearances() {
        for dark in [false, true] {
            XCTAssertGreaterThanOrEqual(LedgerPalette.actionFill(dark: dark).contrast(with: .init(0xFFFFFF)), 4.5)
        }
    }

    func testSemanticTextHasNormalTextContrastOnBothCardSurfaces() {
        for dark in [false, true] {
            let surfaces = dark ? [0x000000, 0x1C1C1E, 0x2C2C2E] : [0xFFFFFF, 0xF2F2F7]
            for role in LedgerPalette.Role.allCases {
                let text = LedgerPalette.text(role, dark: dark)
                for surface in surfaces {
                    XCTAssertGreaterThanOrEqual(text.contrast(with: .init(surface)), 4.5, "\(role), dark=\(dark)")
                    // 徽章与选中项使用同一文字色的半透明底色。
                    let base = LedgerPalette.RGB(surface)
                    let badge = LedgerPalette.RGB(red: text.red * 0.15 + base.red * 0.85,
                                                  green: text.green * 0.15 + base.green * 0.85,
                                                  blue: text.blue * 0.15 + base.blue * 0.85)
                    XCTAssertGreaterThanOrEqual(text.contrast(with: badge), 4.5)
                }
            }
        }
    }

    func testEveryHeatLevelKeepsDayTextReadableInLightAndDark() {
        for dark in [false, true] {
            let text = LedgerPalette.RGB(dark ? 0xFFFFFF : 0x000000)
            for step in 0...100 {
                XCTAssertGreaterThanOrEqual(text.contrast(with: LedgerPalette.heat(Double(step) / 100, dark: dark)), 4.5)
            }
        }
    }

    func testCategoryChartColorsRemainVisibleAgainstCards() {
        for dark in [false, true] {
            for index in 0..<14 {
                let color = LedgerPalette.category(index, dark: dark)
                XCTAssertGreaterThanOrEqual(color.contrast(with: .init(dark ? 0x1C1C1E : 0xFFFFFF)), 3)
            }
        }
    }

    func testCalendarCompactAmountsRetainExactAmountsInRegularFormatter() {
        for (value, label) in [(99999, "999.99"), (100000, "1.0千"), (170993, "1.7千"),
                                (1000000, "1.0万"), (987654321, "987.6万"), (-100000, "-1.0千")] {
            XCTAssertEqual(LedgerFormat.calendarMoney(value), label)
        }
        XCTAssertEqual(LedgerFormat.money(170993), "1,709.93")
    }
    @MainActor func testDynamicColorsResolveWithTheActualUIKitTrait() {
        let colors: [(LedgerPalette.Role, UIColor)] = [(.income, UIColor(LedgerColor.income)),
            (.expense, UIColor(LedgerColor.expense)), (.warning, UIColor(LedgerColor.warning)),
            (.accent, UIColor(LedgerColor.accent)), (.secondary, UIColor(LedgerColor.secondary))]
        for dark in [false, true] {
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            for (role, color) in colors {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
                XCTAssertTrue(color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &alpha))
                let expected = LedgerPalette.text(role, dark: dark)
                XCTAssertEqual(Double(r), expected.red, accuracy: 0.001)
                XCTAssertEqual(Double(g), expected.green, accuracy: 0.001)
                XCTAssertEqual(Double(b), expected.blue, accuracy: 0.001)
                XCTAssertEqual(alpha, 1)
            }
        }
    }

    func testNamedCategoryIconColorsRemainVisibleInLightAndDark() {
        let names = ["餐饮", "购物", "交通", "住宿", "日常", "人情", "娱乐", "旅游", "医疗", "工资", "自定义分类"]
        for dark in [false, true] {
            for name in names {
                let color = LedgerPalette.category(LedgerPalette.categoryIndex(for: name), dark: dark)
                XCTAssertGreaterThanOrEqual(color.contrast(with: .init(dark ? 0x1C1C1E : 0xFFFFFF)), 3, "\(name) dark=\(dark)")
            }
        }
    }

}
