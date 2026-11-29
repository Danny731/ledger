import LedgerCore
import LedgerStore
import SwiftUI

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
}

struct HomeTab: View {
    @Environment(\.modelContext) private var context
    @Bindable var model: AppModel
    let onImportLibrary: () -> Void
    @State private var editing: LedgerTransaction?
    @State private var monthlyDetails: ReportSelection?
    @State private var showNewAccount = false
    @State private var showAccountOrder = false
    @State private var showInactive = false

    var body: some View {
        NavigationStack(path: $model.homePath) {
            VStack(spacing: 0) {
                Picker("主页内容", selection: $model.homePage) {
                    ForEach(HomePage.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .ledgerSegmentedStyle()
                .accessibilityIdentifier("home.page")
                .padding(.horizontal, 20)
                .padding(.vertical, 8)

                TabView(selection: $model.homePage) {
                    monthPage.tag(HomePage.month)
                    assetsPage.tag(HomePage.assets)
                    BudgetView(model: model, isVisible: model.tab == .home && model.homePage == .budget)
                        .tag(HomePage.budget)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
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
            .sheet(item: $monthlyDetails) { selection in
                ReportBillsView(model: model, selection: selection)
            }
        }
    }

    private var monthPage: some View {
        let overview = HomeOverview(transactions: model.transactions, asOf: model.now)
        return List {
            Section {
                VStack(spacing: 12) {
                    HomeSummaryCard(
                        title: "本月结余", caption: overview.monthTitle, icon: "chart.bar.xaxis",
                        amount: overview.balance, tint: LedgerColor.accent,
                        first: ("本月收入", overview.income), second: ("本月支出", overview.expense),
                        identifier: "home.balance",
                        firstAction: { showMonthlyDetails(.income) },
                        secondAction: { showMonthlyDetails(.expense) }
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
                            Button { if bill.kind != .reimbursement && bill.kind != .loanRecovery { editing = bill } } label: {
                                TransactionRow(transaction: bill, metadataStyle: .dayGroup, now: model.now)
                            }
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier("home.bill.\(bill.id)")
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 8) {
                            if day.id == overview.recentDays.first?.id {
                                Text("近三日账单").font(.headline).foregroundStyle(Color.primary)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            Text(LedgerFormat.date(day.date, pattern: "M月d日 EEEE"))
                                .foregroundStyle(LedgerColor.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("home.monthPage")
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
                    Text("余额小计含停用账户。净资产不含标记为“不计净资产”的账户。负债余额保留原符号，正数表示溢缴。")
                        .foregroundStyle(LedgerColor.secondary)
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
