import SwiftUI

struct ServerEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let store: ConfigStore
    let onSaved: (SMBServer) -> Void
    @State private var server: SMBServer
    @State private var password: String
    @State private var portText: String
    @State private var errorMessage: String?

    init(store: ConfigStore, server: SMBServer, onSaved: @escaping (SMBServer) -> Void) {
        self.store = store
        self.onSaved = onSaved
        _server = State(initialValue: server)
        _password = State(initialValue: store.password(for: server.id))
        _portText = State(initialValue: String(server.port))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称", text: $server.name)
                    TextField("电脑 IP 或主机名", text: $server.host)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    HStack {
                        Text("端口")
                        TextField("445", text: $portText).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Section {
                    TextField("Windows 用户名", text: $server.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密码", text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("域（可选）", text: $server.domain)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("身份验证")
                } footer: {
                    Text("使用 Windows 共享账户的密码，而不是 PIN。手机和电脑应在同一局域网内。")
                }
            }
            .navigationTitle("SMB 服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(server.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("无法保存", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func save() {
        do {
            guard let port = Int(portText) else { throw AppFailure("端口必须是整数。") }
            server.port = port
            let normalized = try server.normalized()
            try store.saveServer(normalized, password: password)
            dismiss()
            onSaved(normalized)
        } catch { errorMessage = error.localizedDescription }
    }
}
