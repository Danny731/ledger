import LedgerCore
import LedgerStore
import SwiftUI
import UIKit

enum HomePage: String, CaseIterable {
    case month = "本月"
    case assets = "资产"
    case budget = "预算"
}

enum HomeRoute: Hashable {
    case account(String)
    case management
    case categories
    case recurring
    case shopping
    case backup
    case loans, advances, pendingOrders
}

struct HomeTab: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var model: AppModel
    let onImportLibrary: () -> Void
    @State private var editing: LedgerTransaction?
    @State private var linkedDetail: LinkedBillDestination?
    @State private var repeatingFrom: LedgerTransaction?
    @State private var refundingFrom: LedgerTransaction?
    @State private var pendingDelete: LedgerTransaction?
    @State private var monthlyDetails: ReportSelection?
    @State private var totalBudgetStatus: BudgetService.Status?
    @State private var showNewAccount = false
    @State private var showAccountOrder = false
    @State private var showInactive = false

    var body: some View {
        NavigationStack(path: $model.homePath) {
            VStack(spacing: 0) {
                Picker("主页内容", selection: Binding(
                    get: { model.homePage },
                    set: { page in withAnimation(.snappy(duration: 0.25)) { model.homePage = page } }
                )) {
                    ForEach(HomePage.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .ledgerSegmentedStyle()
                .accessibilityIdentifier("home.page")
                .padding(.horizontal, 20)
                .padding(.vertical, 8)

                Group {
                    switch model.homePage {
                    case .month:
                        monthPage
                    case .assets:
                        assetsPage
                    case .budget:
                        BudgetView(model: model, isVisible: model.tab == .home && model.homePage == .budget)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    HomePageSwipeBridge(
                        isEnabled: model.tab == .home && model.homePath.isEmpty
                            && editing == nil && linkedDetail == nil && repeatingFrom == nil
                            && refundingFrom == nil && monthlyDetails == nil
                            && !showNewAccount && !showAccountOrder
                    ) { delta in
                        let pages = HomePage.allCases
                        guard let current = pages.firstIndex(of: model.homePage) else { return }
                        let next = current + delta
                        guard pages.indices.contains(next) else { return }
                        withAnimation(.snappy(duration: 0.2)) { model.homePage = pages[next] }
                    }
                )
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("主页")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .account(let name): AccountDetailView(model: model, name: name)
                case .management: AccountManagementView()
                case .categories: CategoriesTab(model: model)
                case .recurring: RecurringView(onGenerated: { model.reload(context: context) })
                case .shopping: ShoppingListView(onBought: { model.reload(context: context) })
                case .loans: LoansView(model: model)
                case .advances: AdvancesView(model: model)
                case .pendingOrders: PendingOrdersView(model: model)
                case .backup: BackupView(onLibraryChanged: { model.reload(context: context) })
                }
            }
            .toolbar {
                if model.homePage == .assets {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink("管理", value: HomeRoute.management)
                            .accessibilityIdentifier("accounts.management")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if model.accountStates.count > 1 {
                            Button("账户排序", systemImage: "arrow.up.arrow.down") { showAccountOrder = true }
                                .accessibilityIdentifier("accounts.sort")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showNewAccount = true } label: {
                            Label("新建账户", systemImage: "plus")
                        }
                        .accessibilityIdentifier("accounts.add")
                    }
                }
            }
            .sheet(isPresented: $showNewAccount) { AccountNameEditor(model: model) }
            .sheet(isPresented: $showAccountOrder) {
                AccountOrderSheet(accounts: model.accountStates,
                                  repaymentBanks: AccountBank.repaymentRecipients(in: model.transactions, asOf: model.now)) {
                    model.reload(context: context)
                }
            }
            .sheet(item: $editing) { transaction in
                TransactionForm(mode: .edit(transaction)) { model.reload(context: context) }
            }
            .sheet(item: $linkedDetail) { destination in
                LinkedBillDetailSheet(model: model, destination: destination)
            }
            .sheet(item: $repeatingFrom) { source in
                TransactionForm(mode: .repeatEntry(source)) { model.reload(context: context) }
            }
            .sheet(item: $refundingFrom) { target in
                TransactionForm(mode: .create, presetRefundTarget: target) { model.reload(context: context) }
            }
            .sheet(item: $monthlyDetails) { selection in
                ReportBillsView(model: model, selection: selection)
            }
            .alert("删除这笔账单？", isPresented: .init(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )) {
                Button("删除", role: .destructive) { confirmDelete() }
                Button("取消", role: .cancel) { pendingDelete = nil }
            } message: {
                if InstallmentLedger.plans(model.transactions).contains(where: { $0.id == pendingDelete?.id }) {
                    Text("未登记账户的待还期会一起删除。已有付款账户的还款会保留为单独账单。")
                } else {
                    Text("余额和净资产会随之变化。")
                }
            }
            .onAppear(perform: refreshBudget)
            .onChange(of: model.now) { _, _ in refreshBudget() }
            .onChange(of: model.transactions.count) { _, _ in refreshBudget() }
            .onChange(of: model.homePage) { _, _ in refreshBudget() }
        }
    }

    private var monthPage: some View {
        let overview = HomeOverview(transactions: model.transactions, asOf: model.now)
        let nowParts = LedgerFormat.calendar.dateComponents([.year, .month], from: model.now)
        let monthProgress = nowParts.year.flatMap { y in
            nowParts.month.flatMap { m in
                LedgerMonthProgress.fraction(year: y, month: m, asOf: model.now)
            }
        }
        return List {
            Section {
                VStack(spacing: 12) {
                    HomeSummaryCard(
                        title: "本月结余", caption: overview.monthTitle, icon: "chart.bar.xaxis",
                        amount: overview.balance, tint: LedgerColor.accent,
                        first: ("本月收入", overview.income), second: ("本月支出", overview.expense),
                        identifier: "home.balance",
                        firstAction: { showMonthlyDetails(.income) },
                        secondAction: { showMonthlyDetails(.expense) },
                        budgetStatus: totalBudgetStatus,
                        monthProgress: monthProgress,
                        budgetAction: { model.homePage = .budget }
                    )
                    AddTransactionButton(model: model, fillsWidth: true)
                        .ledgerProminentAction()
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if overview.recentDays.isEmpty {
                Section("近三日账单") {
                    Label("近三日没有已生效的账单", systemImage: "clock")
                        .foregroundStyle(LedgerColor.secondary)
                        .accessibilityIdentifier("home.emptyRecent")
                    if model.transactions.isEmpty {
                        Button("导入历史账单", action: onImportLibrary)
                            .frame(minHeight: 44)
                    }
                }
            } else {
                ForEach(overview.recentDays) { day in
                    Section {
                        ForEach(day.bills) { bill in
                            Button {
                                if let destination = LinkedBillDestination(bill) {
                                    linkedDetail = destination
                                } else if bill.kind != .reimbursement && bill.kind != .loanRecovery && bill.kind != .advanceRecovery {
                                    editing = bill
                                }
                            } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    if !typeSize.isAccessibilitySize {
                                        TransactionIconBadge(transaction: bill)
                                    }
                                    TransactionRow(transaction: bill, metadataStyle: .dayGroup, now: model.now)
                                }
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier("home.bill.\(bill.id)")
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                if !bill.awaitsInstallmentPayment && TransactionEntryPolicy.canRepeat(bill.kind) {
                                    Button {
                                        repeatingFrom = bill
                                    } label: {
                                        Label("再记一笔", systemImage: "plus.square.on.square")
                                    }
                                    .tint(LedgerColor.accent)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if bill.reimbursementClaimID == nil && bill.loanSourceID == nil
                                    && bill.advanceAmount == nil && bill.advanceSourceID == nil
                                    && bill.pendingOrderID == nil
                                    && !model.loanStatements.contains(where: { $0.id == bill.id && !$0.recoveries.isEmpty }) {
                                    Button(role: .destructive) {
                                        pendingDelete = bill
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                                if !TransactionEntryPolicy.eligibleRefunds([bill], accounts: model.accountStates, asOf: model.now).isEmpty {
                                    Button {
                                        refundingFrom = bill
                                    } label: {
                                        Label("退款", systemImage: "arrow.uturn.left")
                                    }
                                    .tint(.orange)
                                }
                            }
                        }
                    } header: {
                        let daySummary = BillGroupSummary.summarize(day.bills, asOf: model.now).compactText
                        VStack(alignment: .leading, spacing: 8) {
                            if day.id == overview.recentDays.first?.id {
                                Text("近三日账单").font(.headline).foregroundStyle(Color.primary)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            LedgerPair {
                                Text(LedgerFormat.date(day.date, pattern: "M月d日 EEEE"))
                                    .foregroundStyle(LedgerColor.secondary)
                            } trailing: {
                                if let daySummary {
                                    Text(daySummary)
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(LedgerColor.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button {
                        model.tab = .bills
                    } label: {
                        HStack {
                            Text("查看全部账单")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(LedgerColor.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(LedgerColor.accent)
                    .accessibilityIdentifier("home.viewAllBills")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("home.monthPage")
    }

    private func refreshBudget() {
        let parts = LedgerFormat.calendar.dateComponents([.year, .month], from: model.now)
        guard let year = parts.year, let month = parts.month else { return }
        let statuses = (try? BudgetService().statuses(
            for: year, month: month, transactions: model.transactions,
            calendar: LedgerFormat.calendar, asOf: model.now, into: context
        )) ?? []
        totalBudgetStatus = statuses.first { $0.isTotal && $0.budget > 0 }
    }

    private func confirmDelete() {
        guard let target = pendingDelete else { return }
        try? EditingService().deleteTransaction(target.id, into: context)
        pendingDelete = nil
        model.reload(context: context)
    }

    private func showMonthlyDetails(_ flow: CategoryFlow) {
        let date = LedgerFormat.calendar.dateComponents([.year, .month], from: model.now)
        guard let year = date.year, let month = date.month else { return }
        monthlyDetails = ReportSelection(year: year, month: month, scope: .monthly(flow))
    }

    private var assetsPage: some View {
        let overview = AccountOverview(states: model.accountStates, balances: model.report?.balances ?? [:])
        let repaymentBanks = AccountBank.repaymentRecipients(in: model.transactions, asOf: model.now)
        return List {
            Section {
                HomeSummaryCard(
                    title: "净资产", caption: nil, icon: "wallet.bifold",
                    amount: model.report?.netWorth ?? 0, tint: LedgerColor.income,
                    first: ("资产余额", overview.assetBalance), second: ("负债余额", overview.liabilityBalance),
                    identifier: "home.netWorth"
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                if !overview.states.isEmpty {
                    Text("净资产包含待收款。余额小计含停用账户。净资产不含标记为“不计净资产”的账户。负债余额保留原符号，正数表示溢缴。")
                        .foregroundStyle(LedgerColor.secondary)
                }
            }

            if let report = model.report, report.receivable > 0 {
                Section {
                    if report.loanReceivable > 0 {
                        NavigationLink(value: HomeRoute.loans) {
                            receivableRow(title: "借出款项", amount: report.loanReceivable)
                        }
                        .accessibilityIdentifier("home.receivable.loans")
                    }
                    if report.advanceReceivable > 0 {
                        NavigationLink(value: HomeRoute.advances) {
                            receivableRow(title: "朋友垫付", amount: report.advanceReceivable)
                        }
                        .accessibilityIdentifier("home.receivable.advances")
                    }
                } header: {
                    LedgerValueRow(title: "待收款", value: "¥\(LedgerFormat.money(report.receivable))")
                        .accessibilityIdentifier("home.receivable.total")
                }
            }

            if model.pendingOrderTotal > 0 {
                Section {
                    NavigationLink(value: HomeRoute.pendingOrders) {
                        receivableRow(title: "\(model.activePendingOrderCount) 笔待付订单", amount: model.pendingOrderTotal)
                    }
                    .accessibilityIdentifier("home.pendingOrders.link")
                } header: {
                    LedgerValueRow(title: "待付订单", value: "¥\(LedgerFormat.money(model.pendingOrderTotal))")
                        .accessibilityIdentifier("home.pendingOrders.total")
                } footer: {
                    Text("已成立但尚未实际付款的订单，不计入当前净资产与本月支出。")
                }
            }
            if overview.states.isEmpty {
                Section {
                    Label("还没有账户", systemImage: "wallet.bifold")
                        .foregroundStyle(LedgerColor.secondary)
                        .accessibilityIdentifier("home.emptyAssets")
                }
            } else {
                if !overview.activeAccounts.isEmpty {
                    Section("账户") {
                        ForEach(overview.activeAccounts, id: \.name) { account in
                            accountLink(account, overview: overview, repaymentBanks: repaymentBanks)
                        }
                    }
                }
                let inactive = overview.inactiveAccounts
                if !inactive.isEmpty {
                    Section {
                        Button {
                            withAnimation { showInactive.toggle() }
                        } label: {
                            HStack {
                                Text("已停用（\(inactive.count)）")
                                Spacer()
                                Image(systemName: showInactive ? "chevron.down" : "chevron.right")
                                    .font(.caption).foregroundStyle(LedgerColor.secondary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                        .accessibilityValue(showInactive ? "已展开" : "已折叠")
                        .accessibilityIdentifier("accounts.inactive")
                        if showInactive {
                            ForEach(inactive, id: \.name) { account in
                                accountLink(account, overview: overview, repaymentBanks: repaymentBanks)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("home.assetsPage")
    }

    private func receivableRow(title: String, amount: Cents) -> some View {
        LedgerPair(alignment: .center) {
            Text(title).fontWeight(.medium)
        } trailing: {
            Text("¥\(LedgerFormat.money(amount))")
                .fontWeight(.semibold).monospacedDigit()
                .contentTransition(.numericText())
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private func accountLink(_ account: AccountState, overview: AccountOverview,
                             repaymentBanks: [String: AccountBank]) -> some View {
        let bank = AccountBank.resolved(for: account, repaymentBanks: repaymentBanks)
        let due = AccountCardType.inferred(for: account, bank: bank) == .credit
            ? CreditCardDue.current(for: account, transactions: model.transactions, asOf: model.now) : nil
        return NavigationLink(value: HomeRoute.account(account.name)) {
            AccountBalanceRow(state: account, balance: overview.balances[account.name] ?? 0,
                              bank: bank, creditDue: due)
        }
        .accessibilityIdentifier("home.account.\(account.name)")
    }
}

private struct HomeSummaryCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let caption: String?
    let icon: String
    let amount: Cents
    let tint: Color
    let first: (label: String, amount: Cents)
    let second: (label: String, amount: Cents)
    let identifier: String
    var firstAction: (() -> Void)?
    var secondAction: (() -> Void)?
    var budgetStatus: BudgetService.Status? = nil
    var monthProgress: Double? = nil
    var budgetAction: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: icon)
                    .font(.headline)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
                if let caption {
                    Text(caption).font(.subheadline).foregroundStyle(LedgerColor.secondary)
                }
                LedgerSummaryAmount(amount: amount, prominent: true)
                    .accessibilityIdentifier(identifier + ".amount")
            }
            Divider()
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout {
                metric(first, action: firstAction)
                metric(second, action: secondAction)
            }
            if let budgetStatus, let progress = budgetStatus.progress, let budgetAction {
                Divider()
                Button(action: budgetAction) {
                    VStack(alignment: .leading, spacing: 6) {
                        LedgerPair {
                            Text("本月预算").font(.caption).foregroundStyle(LedgerColor.secondary)
                        } trailing: {
                            Text(LedgerFormat.budgetAvailability(budget: budgetStatus.budget, spent: budgetStatus.spent))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(budgetStatus.isOver ? LedgerColor.expense : LedgerColor.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill(budgetStatus.isOver ? LedgerColor.expense : tint)
                                    .frame(width: geo.size.width * min(max(progress, 0), 1))
                                if let monthProgress {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(Color.primary.opacity(0.45))
                                        .frame(width: 2, height: 10)
                                        .offset(x: max(0, min(geo.size.width - 2, geo.size.width * monthProgress - 1)))
                                }
                            }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.budgetSummary")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 24)
            shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
            shape.fill(LinearGradient(colors: [tint.opacity(0.11), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.strokeBorder(tint.opacity(0.22))
        }
    }

    @ViewBuilder
    private func metric(_ item: (label: String, amount: Cents), action: (() -> Void)?) -> some View {
        if let action {
            Button(action: action) {
                HStack(spacing: 6) {
                    metricValue(item)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier + "." + item.label)
        } else {
            metricValue(item)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(identifier + "." + item.label)
        }
    }

    private func metricValue(_ item: (label: String, amount: Cents)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.label).font(.caption).foregroundStyle(LedgerColor.secondary)
            LedgerSummaryAmount(amount: item.amount)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HomePageSwipeBridge: UIViewRepresentable {
    let isEnabled: Bool
    let onStep: (Int) -> Void

    func makeUIView(context: Context) -> HomePageSwipeView {
        let view = HomePageSwipeView()
        view.isSwipeEnabled = isEnabled
        view.onStep = onStep
        return view
    }

    func updateUIView(_ uiView: HomePageSwipeView, context: Context) {
        uiView.isSwipeEnabled = isEnabled
        uiView.onStep = onStep
    }

    static func dismantleUIView(_ uiView: HomePageSwipeView, coordinator: ()) {
        uiView.detach()
    }
}

private final class HomePageSwipeView: UIView, UIGestureRecognizerDelegate {
    var isSwipeEnabled = true
    var onStep: ((Int) -> Void)?
    private weak var attachedHost: UIView?
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        pan.cancelsTouchesInView = true
        pan.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        detach()
        guard let host = window else { return }
        host.addGestureRecognizer(pan)
        attachedHost = host
    }

    func detach() {
        if let attachedHost {
            attachedHost.removeGestureRecognizer(pan)
            self.attachedHost = nil
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer is UIPanGestureRecognizer
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isSwipeEnabled, window != nil,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        guard bounds.contains(pan.location(in: self)) else { return false }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y) * 1.2
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let translation = recognizer.translation(in: self)
        guard abs(translation.x) > 75, abs(translation.x) > abs(translation.y) * 1.5 else { return }
        onStep?(translation.x < 0 ? 1 : -1)
    }
}
