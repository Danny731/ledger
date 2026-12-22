import LedgerStore
import SwiftData
import SwiftUI

@main
struct LedgerApp: App {
    private let container: ModelContainer = {
        #if UI_TESTING
        return UITestSupport.container()
        #else
        return try! ModelContainer(for: Account.self, Category.self, Subcategory.self, Transaction.self,
                                   Budget.self, RecurringRule.self, ShoppingItem.self, ReimbursementClaim.self, PendingOrder.self)
        #endif
    }()

    @ViewBuilder private var root: some View {
        #if UI_TESTING
        RootView().modifier(LedgerTestAppearance())
        #else
        RootView()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            root
                .tint(LedgerColor.accent)
                .environment(\.locale, LedgerFormat.locale)
                .environment(\.calendar, LedgerFormat.calendar)
                .environment(\.timeZone, LedgerFormat.calendar.timeZone)
        }
        .modelContainer(container)
    }
}
