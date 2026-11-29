import LedgerCore
import LedgerStore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 在主页资产页的「管理」中打开备份与恢复，导出到「文件」应用里用户选择的位置。
struct BackupView: View {
    @Environment(\.modelContext) private var context
    var onLibraryChanged: () -> Void

    @AppStorage("lastBackupDate") private var lastBackupDate: Double = 0
    @State private var showExporter = false
    @State private var showRestorePicker = false
    @State private var pendingRestoreURL: URL?
    @State private var backupData: Data?
    @State private var message: String?
    @State private var confirmRestore = false

    var body: some View {
        List {
            Section("备份") {
                LedgerPair { Text("上次备份") } trailing: {
                    Text(lastBackupText).foregroundStyle(LedgerColor.secondary)
                }
                Button {
                    backup()
                } label: {
                    Label("备份到文件…", systemImage: "square.and.arrow.up")
                }
            }
            Section {
                Button(role: .destructive) {
                    showRestorePicker = true
                } label: {
                    Label("从备份文件恢复…", systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text("恢复会先清空当前全部数据，再写入备份文件的内容。")
            }
            if let message {
                Section { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("备份")
        .fileExporter(
            isPresented: $showExporter,
            document: backupData.map(LedgerBackupDocument.init),
            contentType: .json,
            defaultFilename: defaultBackupName
        ) { outcome in
            switch outcome {
            case .success:
                lastBackupDate = Date.now.timeIntervalSince1970
                message = "备份已保存。"
            case .failure(let error):
                message = "备份失败：\(error.localizedDescription)"
            }
            backupData = nil
        }
        .fileImporter(isPresented: $showRestorePicker, allowedContentTypes: [.json]) { outcome in
            switch outcome {
            case .success(let url): pendingRestoreURL = url; confirmRestore = true
            case .failure: message = "无法读取所选文件"
            }
        }
        .alert("恢复备份？", isPresented: $confirmRestore) {
            Button("清空并恢复", role: .destructive) { restore() }
            Button("取消", role: .cancel) { pendingRestoreURL = nil }
        } message: {
            Text("当前账簿数据会被备份替换，包括报销单和到账记录。此操作不可撤销。")
        }
    }

    private var lastBackupText: String {
        guard lastBackupDate > 0 else { return "还没有备份过" }
        let date = Date(timeIntervalSince1970: lastBackupDate)
        return date.formatted(.relative(presentation: .named).locale(LedgerFormat.locale))
    }

    private var defaultBackupName: String {
        "账簿备份-\(LedgerFormat.date(Date.now, pattern: "yyyy-MM-dd"))"
    }

    private func backup() {
        do {
            let document = try BackupService().exportDocument(from: context)
            backupData = try BackupCodec.encode(document)
            showExporter = true
        } catch {
            message = "备份失败：\(error.localizedDescription)"
        }
    }

    private func restore() {
        guard let url = pendingRestoreURL else { return }
        defer { pendingRestoreURL = nil }
        guard url.startAccessingSecurityScopedResource() else {
            message = "无法读取所选文件"
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try Data(contentsOf: url)
            let document = try BackupCodec.decode(data)
            let service = BackupService()
            try service.replaceLibrary(with: document, in: context)
            message = "已恢复 \(document.transactions.count) 笔账单、\(document.accounts.count) 个账户、\(document.shoppingItems.count) 项购物清单。"
            onLibraryChanged()
        } catch BackupCodec.CodecError.notABackup {
            message = "这不是账簿备份文件。"
        } catch BackupCodec.CodecError.unsupportedVersion(let version) {
            message = "备份版本（\(version)）比当前应用支持的更新，请先更新应用。"
        } catch {
            message = "恢复失败：\(error.localizedDescription)"
        }
    }
}

/// fileExporter 用的 FileDocument 壳。
struct LedgerBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
