import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI

enum AppTab: Hashable {
    case home, bills, reports, tools
}

struct QuickEntryRequest: Identifiable {
    let id = UUID()
    let presetAccount: String?
}

@Observable
@MainActor
final class AppModel {
    var tab: AppTab = .home
    var billSort: BillSort = .date
    var homePage: HomePage = .month
    var homePath: [HomeRoute] = []
    var quickEntry: QuickEntryRequest?
    var transactions: [LedgerTransaction] = []
    var accountStates: [AccountState] = []
    var reimbursementStatements: [ReimbursementStatement] = []
    var loanStatements: [LoanStatement] = []
    var report: ReplayReport?
    var now: Date = LedgerClock.now

    func openAssets() {
        homePath = []
        homePage = .assets
        tab = .home
    }

    /// 已生效的账单（不含分期待还）。报表和月度统计用这个。
    var effectiveTransactions: [LedgerTransaction] {
        LedgerTransaction.effectiveOnly(transactions, asOf: now)
    }

    func reload(context: ModelContext, now: Date = LedgerClock.now) {
        self.now = now
        // 定时记账：切前台/刷新时补记漏掉的周期。
        try? RecurringService().catchUp(asOf: now, into: context)
        let service = LibraryService()
        transactions = (try? service.loadTransactions(from: context)) ?? []
        accountStates = (try? service.loadAccountStates(from: context)) ?? []
        reimbursementStatements = (try? ReimbursementService().statements(transactions: transactions, in: context)) ?? []
        loanStatements = LoanLedger.statements(transactions, asOf: now)
        let excluded = Set(accountStates.filter(\.excludedFromNetWorth).map(\.name))
        // 待还账单（分期排期）不进余额和统计。
        report = LedgerReplay.run(transactions: LedgerTransaction.effectiveOnly(transactions, asOf: now), excludedFromNetWorth: excluded)
    }

    var billTransactions: [LedgerTransaction] { transactions.filter { !$0.isInstallmentSchedule } }

    var isEmpty: Bool { transactions.isEmpty }
}

struct RootView: View {
    static let quickDraftKey = "quickEntryDraft"

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = AppModel()
    @State private var showImport = false
    @State private var restoredQuickEntry = false
    @AppStorage(RootView.quickDraftKey) private var quickDraftData = Data()

    var body: some View {
        TabView(selection: $model.tab) {
            HomeTab(model: model, onImportLibrary: { showImport = true })
                .tabItem { Label("主页", systemImage: "house") }
                .tag(AppTab.home)
            BillsTab(model: model, onImportLibrary: { showImport = true })
                .tabItem { Label("账单", systemImage: "list.bullet.rectangle") }
                .tag(AppTab.bills)
            ReportsTab(model: model)
                .tabItem { Label("报表", systemImage: "chart.pie") }
                .tag(AppTab.reports)
            ToolsTab(model: model)
                .tabItem { Label("工具", systemImage: "wrench.and.screwdriver") }
                .tag(AppTab.tools)
        }
        .sheet(isPresented: $showImport, onDismiss: { model.reload(context: context) }) {
            ImportSheet()
        }
        .sheet(item: $model.quickEntry, onDismiss: {
            quickDraftData = Data()
        }) { request in
            TransactionForm(mode: .create, presetAccount: request.presetAccount,
                            restoredQuickDraft: decodeQuickDraft(),
                            onQuickDraftChanged: { draft in
                                guard model.quickEntry?.id == request.id else { return }
                                let data = draft.flatMap { try? JSONEncoder().encode($0) } ?? Data()
                                if data != quickDraftData { quickDraftData = data }
                            }) {
                quickDraftData = Data()
                model.reload(context: context)
            }
        }
        .onAppear {
            model.reload(context: context)
            guard !restoredQuickEntry else { return }
            restoredQuickEntry = true
            if decodeQuickDraft() != nil {
                model.quickEntry = QuickEntryRequest(presetAccount: nil)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.reload(context: context) }
        }

    }

    private func decodeQuickDraft() -> TransactionForm.QuickDraft? {
        try? JSONDecoder().decode(TransactionForm.QuickDraft.self, from: quickDraftData)
    }
}

/// 主页和导航栏共用的快速记账入口。
struct AddTransactionButton: View {
    let model: AppModel
    var presetAccount: String?
    var fillsWidth = false

    var body: some View {
        Button { model.quickEntry = QuickEntryRequest(presetAccount: presetAccount) } label: {
            if fillsWidth {
                Text("记一笔")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                Label("记一笔", systemImage: "plus")
            }
        }
            .accessibilityIdentifier("addTransaction")
    }
}
