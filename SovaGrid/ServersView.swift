// SPDX-License-Identifier: MIT
// SovaGrid — Copyright (C) 2026 Jigokuraku01

import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ServersView: View {
    @EnvironmentObject private var store: ServerStore
    @State private var showingAdd = false

    var body: some View {
        NavigationStack {
            List {
                if store.servers.isEmpty {
                    ContentUnavailableView("Нет SSH-серверов", systemImage: "terminal", description: Text("Добавьте сервер, чтобы открыть терминал."))
                }
                ForEach(store.servers) { server in
                    NavigationLink {
                        TerminalScreen(server: server, publicKey: store.publicKey(for: server),
                                       jumpPublicKey: store.jumpPublicKey(for: server))
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(server.name).font(.headline)
                            Text(server.address).font(.subheadline).foregroundStyle(.secondary)
                            if server.intermediates.count > 1 {
                                Text("SSH-маршрут · переходов \(server.intermediates.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if let jump = server.intermediates.first {
                                Text("Через \(jump.address)").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(server.auth.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .onDelete(perform: store.remove)
            }
            .navigationTitle("SSH-серверы")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        SSHKeysView()
                    } label: { Label("SSH-ключи", systemImage: "key") }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAdd = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Добавить сервер")
                }
            }
            .sheet(isPresented: $showingAdd) { AddServerView() }
        }
    }
}

struct AddServerView: View {
    private enum KeySource: String, CaseIterable, Identifiable {
        case generated = "Создать новый"
        case saved = "Мои ключи"
        case imported = "Импортировать"
        var id: String { rawValue }
    }
    @EnvironmentObject private var store: ServerStore
    @EnvironmentObject private var keys: SSHKeyStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var name = ""
    @State private var host = ""
    @State private var port = "22"
    @State private var username = ""
    @State private var auth: SSHAuthKind = .password
    @State private var password = ""
    @State private var viaJump = false
    @State private var jumpHost = ""
    @State private var jumpPort = "22"
    @State private var jumpUsername = ""
    @State private var jumpAuth: SSHAuthKind = .password
    @State private var jumpPassword = ""
    @State private var additionalHops: [SSHAdditionalHopDraft] = []
    @State private var targetImportedKey: Data?
    @State private var targetKeyPassphrase = ""
    @State private var targetKeySource: KeySource = .generated
    @State private var targetSavedKeyID: UUID?
    @State private var targetKeyName = ""
    @State private var jumpImportedKey: Data?
    @State private var jumpKeyPassphrase = ""
    @State private var jumpKeySource: KeySource = .generated
    @State private var jumpSavedKeyID: UUID?
    @State private var jumpKeyName = ""
    @State private var importingKey = false
    @State private var importingJumpKey = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                targetSection
                Section("SSH-вход на конечный сервер") {
                    Picker("Способ", selection: $auth) {
                        ForEach(SSHAuthKind.allCases) { kind in Text(kind.rawValue).tag(kind) }
                    }
                    if auth == .password {
                        SecureField("SSH-пароль", text: $password)
                    } else {
                        Picker("Ключ сервера", selection: $targetKeySource) {
                            ForEach(KeySource.allCases) { source in Text(source.rawValue).tag(source) }
                        }
                        if targetKeySource == .saved {
                            Picker("Мой ключ сервера", selection: $targetSavedKeyID) {
                                Text("Выберите ключ").tag(nil as UUID?)
                                ForEach(keys.keys) { key in Text(key.name).tag(Optional(key.id)) }
                            }
                            if let id = targetSavedKeyID, let publicKey = keys.publicKey(for: id) {
                                SSHPublicKeyView(publicKey: publicKey)
                                Text("Добавьте этот открытый ключ на сервер для пользователя, указанного выше, затем сохраните профиль.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            NavigationLink("Создать SSH-ключ") { SSHKeysView() }
                        }
                        if targetKeySource == .imported {
                            SecureField("Парольная фраза ключа, если есть", text: $targetKeyPassphrase)
                            Button("Выбрать приватный ключ OpenSSH") {
                                targetImportedKey = nil
                                targetKeyName = ""
                                importingJumpKey = false
                                importingKey = true
                            }
                            if targetImportedKey != nil {
                                Label("Выбран ключ: \(targetKeyName)", systemImage: "checkmark.shield")
                                    .font(.footnote)
                            }
                        }
                        if targetKeySource == .generated {
                            Button("Создать ключ и показать открытый ключ") { createKey(forJump: false) }
                            Text("Сначала создайте ключ. Его открытую часть можно будет скопировать и добавить на сервер до сохранения профиля.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if targetKeySource == .imported {
                            Text("Если ключ зашифрован, сначала введите его парольную фразу. Она нужна только при импорте и не сохраняется. Открытый ключ должен быть разрешён на сервере.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Промежуточные SSH-серверы") {
                    Toggle("Через VPS или другой SSH-сервер", isOn: $viaJump)
                        .accessibilityIdentifier("ssh-via-jump")
                    if viaJump {
                        Text("Первый переход должен быть доступен с этого устройства. Например, маршрут может идти через vps.example.com:22 к цели 10.0.0.15:22. Укажите SSH-порт, пользователя и способ входа именно на VPS.")
                            .font(.footnote).foregroundStyle(.secondary)
                        TextField("IP или DNS-имя первого перехода", text: $jumpHost).serverTextInput()
                            .accessibilityIdentifier("ssh-first-hop-host")
                        TextField("SSH-порт первого перехода", text: $jumpPort).serverNumberInput()
                            .accessibilityIdentifier("ssh-first-hop-port")
                        TextField("SSH-пользователь первого перехода", text: $jumpUsername).serverTextInput()
                            .accessibilityIdentifier("ssh-first-hop-user")
                        Picker("Вход на переходе", selection: $jumpAuth) {
                            ForEach(SSHAuthKind.allCases) { kind in Text(kind.rawValue).tag(kind) }
                        }
                        if jumpAuth == .password {
                            SecureField("SSH-пароль перехода", text: $jumpPassword)
                        } else {
                            Picker("Ключ перехода", selection: $jumpKeySource) {
                                ForEach(KeySource.allCases) { source in Text(source.rawValue).tag(source) }
                            }
                            if jumpKeySource == .saved {
                                Picker("Мой ключ перехода", selection: $jumpSavedKeyID) {
                                    Text("Выберите ключ").tag(nil as UUID?)
                                    ForEach(keys.keys) { key in Text(key.name).tag(Optional(key.id)) }
                                }
                                if let id = jumpSavedKeyID, let publicKey = keys.publicKey(for: id) {
                                    SSHPublicKeyView(publicKey: publicKey)
                                    Text("Добавьте этот открытый ключ на промежуточный сервер для пользователя перехода, затем сохраните профиль.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                NavigationLink("Создать SSH-ключ перехода") { SSHKeysView() }
                            }
                            if jumpKeySource == .imported {
                                SecureField("Парольная фраза ключа перехода, если есть", text: $jumpKeyPassphrase)
                                Button("Выбрать ключ промежуточного сервера") {
                                    jumpImportedKey = nil
                                    jumpKeyName = ""
                                    importingJumpKey = true
                                    importingKey = true
                                }
                                if jumpImportedKey != nil {
                                    Label("Выбран ключ: \(jumpKeyName)", systemImage: "checkmark.shield")
                                        .font(.footnote)
                                }
                            }
                            if jumpKeySource == .generated {
                                Button("Создать ключ перехода и показать открытый ключ") { createKey(forJump: true) }
                                Text("Сначала создайте ключ перехода. Его открытую часть можно будет добавить на промежуточный сервер до сохранения профиля.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else if jumpKeySource == .imported {
                                Text("Если ключ перехода зашифрован, сначала введите его парольную фразу. Она не сохраняется.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if viaJump { additionalRoute }
            }
            .navigationTitle("Новый сервер")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { clearSecrets(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { save() } }
            }
            .fileImporter(isPresented: $importingKey, allowedContentTypes: [.item]) { result in
                let forJump = importingJumpKey
                let passphrase = forJump ? jumpKeyPassphrase : targetKeyPassphrase
                defer {
                    if forJump { jumpKeyPassphrase = "" } else { targetKeyPassphrase = "" }
                }
                switch result {
                case .success(let url):
                    do {
                        let seed = try OpenSSHPrivateKey.importSeed(from: url, passphrase: passphrase)
                        if forJump {
                            jumpImportedKey = seed
                            jumpKeyName = url.lastPathComponent
                        } else {
                            targetImportedKey = seed
                            targetKeyName = url.lastPathComponent
                        }
                    } catch { self.error = error.localizedDescription }
                case .failure(let failure):
                    if (failure as? CocoaError)?.code != .userCancelled {
                        error = "Не удалось открыть выбранный SSH-ключ."
                    }
                }
            }
            .alert("Ошибка ключа или профиля", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("ОК") { error = nil }
            } message: { Text(error ?? "") }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                clearSecrets()
            }
        }
        .onDisappear {
            targetKeyPassphrase = ""
            jumpKeyPassphrase = ""
        }
        .onChange(of: auth) { _, kind in
            if kind != .ed25519 { targetKeyPassphrase = "" }
        }
        .onChange(of: jumpAuth) { _, kind in
            if kind != .ed25519 { jumpKeyPassphrase = "" }
        }
        .onChange(of: viaJump) { _, enabled in
            if !enabled {
                jumpPassword = ""
                jumpKeyPassphrase = ""
                additionalHops.removeAll()
            }
        }
        .onChange(of: targetKeySource) { _, source in
            if source != .imported { targetImportedKey = nil; targetKeyName = ""; targetKeyPassphrase = "" }
        }
        .onChange(of: jumpKeySource) { _, source in
            if source != .imported { jumpImportedKey = nil; jumpKeyName = ""; jumpKeyPassphrase = "" }
        }
    }

    private var targetSection: some View {
        Section("Конечный сервер") {
            TextField("Название", text: $name)
            TextField("IP или DNS-имя цели", text: $host).serverTextInput()
                .accessibilityIdentifier("ssh-target-host")
            TextField("SSH-порт цели", text: $port).serverNumberInput()
                .accessibilityIdentifier("ssh-target-port")
            TextField("SSH-пользователь цели", text: $username).serverTextInput()
                .accessibilityIdentifier("ssh-target-user")
            Text(viaJump
                ? "Укажите IP или DNS-имя цели, видимое с последнего перехода. Порт и SSH-логин относятся к конечной машине."
                : "Для прямого подключения укажите IP или DNS-имя, доступное с этого устройства. Например, server.example.com, порт 22. Введите SSH-логин этого сервера.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var additionalRoute: some View {
        Section("Следующие переходы") {
            Text("Каждый следующий узел должен быть доступен с предыдущего. Укажите собственные SSH-реквизиты каждого узла.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach($additionalHops) { $hop in
                if let index = additionalHops.firstIndex(where: { $0.id == hop.id }) {
                    let id = hop.id
                    SSHAdditionalHopEditor(draft: $hop, number: index + 2,
                        moveUp: index > 0 ? { moveHop(id, direction: -1) } : nil,
                        moveDown: index < additionalHops.count - 1 ? { moveHop(id, direction: 1) } : nil,
                        remove: { additionalHops.removeAll { $0.id == id } })
                }
            }
            Button("Добавить переход") { additionalHops.append(SSHAdditionalHopDraft()) }
                .disabled(additionalHops.count >= SSHServer.maximumHops - 1)
        }
        Section("Обратный туннель") {
            Text("Если туннель уже работает, адрес цели — 127.0.0.1 на последнем переходе. Для -R 2222:localhost:22 введите 2222 в SSH-порт цели. SSH-порт VPS остаётся своим, обычно 22. Логин цели относится к домашнему серверу.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Подставить адрес цели 127.0.0.1") {
                if host.trimmingCharacters(in: .whitespacesAndNewlines) != "127.0.0.1" {
                    host = "127.0.0.1"
                    port = ""
                }
            }
        }
    }

    private func moveHop(_ id: UUID, direction: Int) {
        guard let index = additionalHops.firstIndex(where: { $0.id == id }),
              additionalHops.indices.contains(index + direction) else { return }
        additionalHops.swapAt(index, index + direction)
    }

    private func save() {
        if auth == .ed25519 && targetKeySource == .generated {
            error = "Сначала нажмите «Создать ключ и показать открытый ключ», добавьте его на сервер и затем сохраните профиль."
            return
        }
        if viaJump && jumpAuth == .ed25519 && jumpKeySource == .generated {
            error = "Сначала создайте ключ перехода, добавьте его на промежуточный сервер и затем сохраните профиль."
            return
        }
        if viaJump && jumpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            error = ServerStoreError.invalidJumpAddress.localizedDescription
            return
        }
        if auth == .ed25519 && targetKeySource == .imported && targetImportedKey == nil {
            error = "Выберите приватный ключ сервера. После ухода в фон файл нужно выбрать снова."
            return
        }
        if viaJump && jumpAuth == .ed25519 && jumpKeySource == .imported && jumpImportedKey == nil {
            error = "Выберите приватный ключ промежуточного сервера. После ухода в фон файл нужно выбрать снова."
            return
        }
        do {
            let targetKey = auth == .ed25519
                ? try selectedKey(source: targetKeySource, imported: targetImportedKey, savedID: targetSavedKeyID) : nil
            let jumpKey = viaJump && jumpAuth == .ed25519
                ? try selectedKey(source: jumpKeySource, imported: jumpImportedKey, savedID: jumpSavedKeyID) : nil
            let route = try (viaJump ? additionalHops : []).map { hop in
                let key: Data?
                if hop.auth == .ed25519 {
                    guard let keyID = hop.savedKeyID else { throw SSHKeyStoreError.missingKey }
                    key = try keys.privateSeed(for: keyID)
                } else {
                    key = nil
                }
                return SSHHopInput(host: hop.host, port: Int(hop.port) ?? 0, username: hop.username,
                                   auth: hop.auth, password: hop.password, privateKey: key)
            }
            try store.add(name: name, host: host, port: Int(port) ?? 0, username: username, auth: auth, password: password,
                          jumpHost: viaJump ? jumpHost : "", jumpPort: Int(jumpPort) ?? 0,
                          jumpUsername: jumpUsername, jumpAuth: jumpAuth, jumpPassword: jumpPassword,
                          targetPrivateKey: auth == .ed25519 ? targetKey : nil,
                          jumpPrivateKey: jumpKey, additionalHops: route)
            clearSecrets()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func selectedKey(source: KeySource, imported: Data?, savedID: UUID?) throws -> Data? {
        switch source {
        case .generated: return nil
        case .imported: return imported
        case .saved:
            guard let savedID else { throw SSHKeyStoreError.missingKey }
            return try keys.privateSeed(for: savedID)
        }
    }

    private func createKey(forJump: Bool) {
        do {
            let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let record = try keys.create(name: base.isEmpty
                ? (forJump ? "Ключ промежуточного сервера" : "Ключ сервера")
                : String(base.prefix(60)) + (forJump ? " · переход" : " · сервер"))
            if forJump {
                jumpSavedKeyID = record.id
                jumpKeySource = .saved
            } else {
                targetSavedKeyID = record.id
                targetKeySource = .saved
            }
        } catch { self.error = error.localizedDescription }
    }

    private func clearSecrets() {
        password = ""
        jumpPassword = ""
        targetKeyPassphrase = ""
        jumpKeyPassphrase = ""
        targetImportedKey = nil
        jumpImportedKey = nil
        targetKeyName = ""
        jumpKeyName = ""
        for index in additionalHops.indices { additionalHops[index].password = "" }
    }
}

private struct SSHAdditionalHopDraft: Identifiable {
    let id = UUID()
    var host = ""
    var port = "22"
    var username = ""
    var auth: SSHAuthKind = .password
    var password = ""
    var savedKeyID: UUID?
}

private struct SSHAdditionalHopEditor: View {
    @EnvironmentObject private var keys: SSHKeyStore
    @State private var expanded = true
    @Binding var draft: SSHAdditionalHopDraft
    let number: Int
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    let remove: () -> Void

    var body: some View {
        DisclosureGroup(draft.host.isEmpty ? "Переход \(number)" : "Переход \(number) · \(draft.host)",
                        isExpanded: $expanded) {
            TextField("IP или DNS-имя перехода", text: $draft.host).serverTextInput()
            TextField("SSH-порт перехода", text: $draft.port).serverNumberInput()
            TextField("SSH-пользователь перехода", text: $draft.username).serverTextInput()
            Picker("Способ входа", selection: $draft.auth) {
                ForEach(SSHAuthKind.allCases) { kind in Text(kind.rawValue).tag(kind) }
            }
            if draft.auth == .password {
                SecureField("Пароль SSH", text: $draft.password)
            } else {
                Picker("SSH-ключ", selection: $draft.savedKeyID) {
                    Text("Выберите ключ").tag(nil as UUID?)
                    ForEach(keys.keys) { key in Text(key.name).tag(Optional(key.id)) }
                }
                if let id = draft.savedKeyID, let publicKey = keys.publicKey(for: id) {
                    SSHPublicKeyView(publicKey: publicKey)
                }
                NavigationLink("Управлять SSH-ключами") { SSHKeysView() }
            }
            HStack {
                if let moveUp { Button("Выше", action: moveUp) }
                if let moveDown { Button("Ниже", action: moveDown) }
                Spacer()
                Button("Убрать переход", role: .destructive, action: remove)
            }
            .buttonStyle(.borderless)
        }
        .onChange(of: draft.auth) { _, _ in draft.password = "" }
    }
}

struct TerminalScreen: View {
    let server: SSHServer
    let publicKey: String?
    let jumpPublicKey: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session = SSHSession()
    @State private var showPublicKey = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(session.status.hasPrefix("Подключено") ? .green : .orange).frame(width: 8, height: 8)
                Text(session.status).font(.caption).lineLimit(1)
                Spacer()
                if session.status == "Отключено" {
                    Button("Подключить") { session.connect(to: server) }.font(.caption)
                }
                Button("Ctrl-C") { session.send([3]) }.font(.caption)
                    .disabled(!session.status.hasPrefix("Подключено"))
            }
            .padding(.horizontal)
            .padding(.vertical, 9)
            TerminalBridge(session: session)
                .background(colorScheme == .dark
                            ? Color(red: 0.05, green: 0.07, blue: 0.11)
                            : Color(red: 0.98, green: 0.985, blue: 1))
        }
        .navigationTitle(server.name)
        .toolbar {
            if publicKey != nil || jumpPublicKey != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(jumpPublicKey == nil ? "Открытый ключ" : "SSH-ключи") { showPublicKey = true }
                }
            }
        }
        .sheet(isPresented: $showPublicKey) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let publicKey {
                            Text("Ключ сервера назначения").font(.headline)
                            Text(publicKey).font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                            Button(jumpPublicKey == nil ? "Скопировать" : "Скопировать ключ назначения") {
                                copy(publicKey)
                            }
                        }
                        if let jumpPublicKey {
                            Text("Ключ промежуточного сервера").font(.headline)
                            Text(jumpPublicKey).font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                            Button("Скопировать ключ перехода") {
                                copy(jumpPublicKey)
                            }
                        }
                    }
                    .padding()
                }
                .navigationTitle("SSH-ключи")
            }
        }
        .alert("Новый ключ сервера", isPresented: Binding(get: { session.hostChallenge != nil }, set: { _ in })) {
            Button("Доверять") { session.acceptHostKey(true) }
            Button("Отмена", role: .cancel) { session.acceptHostKey(false) }
        } message: {
            Text("\(session.hostChallenge?.address ?? "")\nSHA256:\(session.hostChallenge?.fingerprint ?? "")\nСверьте отпечаток с администратором сервера перед подтверждением.")
        }
        .alert("SSH-ошибка", isPresented: Binding(get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("ОК") { session.errorMessage = nil }
        } message: { Text(session.errorMessage ?? "") }
        .task { session.connect(to: server) }
        .onDisappear { session.disconnect() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.disconnect() }
        }
    }

    private func copy(_ key: String) {
        #if os(iOS)
        UIPasteboard.general.string = key
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
        #endif
    }
}

extension View {
    @ViewBuilder func serverTextInput() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        self
        #endif
    }

    @ViewBuilder func serverNumberInput() -> some View {
        #if os(iOS)
        self.keyboardType(.numberPad)
        #else
        self
        #endif
    }
}
