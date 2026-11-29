import Foundation
import LedgerCore
import LedgerStore
import Observation
import SwiftData
import SwiftUI

/// 导入流程的状态机：选文件 → 确认账户 → 核对 → 写入。
@Observable
@MainActor
final class ImportViewModel {
    enum Stage: Equatable {
        case picking
        case confirming
        case reviewing
        case done
    }

    private(set) var stage: Stage = .picking
    private(set) var fileName: String = ""
    private(set) var result: ImportResult?
    private(set) var confirmations: [AccountConfirmation] = []
    var errorText: String?

    /// 预演：确认后的账户设置下，各账户余额、净资产、快照对账结果。
    private(set) var preview: ReplayReport?
    private(set) var checkpointSummary: (passed: Int, total: Int) = (0, 0)

    var onImported: (() -> Void)?

    func loadFile(url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            errorText = "无法读取所选文件"
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let imported = try XiaoqingImporter().importCSV(text)
            result = imported
            fileName = url.lastPathComponent
            confirmations = imported.accounts.map {
                AccountConfirmation(name: $0.name, isLiability: $0.isLiability, excludedFromNetWorth: $0.excludedFromNetWorth)
            }
            rebuildPreview()
            stage = .confirming
            errorText = nil
        } catch {
            errorText = describe(error)
        }
    }

    func updateConfirmation(_ name: String, isLiability: Bool? = nil, excludedFromNetWorth: Bool? = nil) {
        guard let index = confirmations.firstIndex(where: { $0.name == name }) else { return }
        if let isLiability { confirmations[index].isLiability = isLiability }
        if let excludedFromNetWorth { confirmations[index].excludedFromNetWorth = excludedFromNetWorth }
        rebuildPreview()
    }

    func proceedToReview() {
        rebuildPreview()
        stage = .reviewing
    }

    func backToConfirming() {
        stage = .confirming
    }

    func write(into container: ModelContainer) {
        guard let result else { return }
        do {
            try LibraryService().importResult(result, confirmations: confirmations, into: container)
            stage = .done
            onImported?()
        } catch {
            errorText = describe(error)
        }
    }

    func reset() {
        stage = .picking
        fileName = ""
        result = nil
        confirmations = []
        preview = nil
        errorText = nil
    }

    private func rebuildPreview() {
        guard let result else { return }
        let excluded = Set(confirmations.filter(\.excludedFromNetWorth).map(\.name))
        preview = LedgerReplay.run(
            transactions: result.transactions, checkpoints: result.checkpoints, excludedFromNetWorth: excluded
        )
        checkpointSummary = (preview?.checkpoints.filter(\.passed).count ?? 0, result.checkpoints.count)
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case XiaoqingImportError.empty:
            return "文件是空的"
        case XiaoqingImportError.missingColumns(let columns):
            return "缺少必需的列：\(columns.joined(separator: "、"))"
        case XiaoqingImportError.unknownAccounts(let names):
            return "文件里没有这些账户：\(names.joined(separator: "、"))"
        case ImportError.libraryNotEmpty:
            return "库里已有数据。请先清空，或直接使用现有数据"
        case ImportError.rowsFailedToImport(let count):
            return "\(count) 行无法导入，已停止"
        case ImportError.missingAccounts(let names):
            return "账户信息缺失：\(names.joined(separator: "、"))"
        default:
            return error.localizedDescription
        }
    }
}
