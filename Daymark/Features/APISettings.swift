import SwiftUI

struct APISettings: View {
    @State private var vendor = ChatVendor.deepseek
    @State private var address = ChatVendor.deepseek.address
    @State private var model = ChatVendor.deepseek.model
    @State private var key = ""
    @State private var profile: APIProfile?
    @State private var message: String?
    @State private var removing = false
    @State private var test: Task<Void,Never>?
    private var canReuseKey: Bool { profile?.address == address && profile?.vendor == vendor }
    var body: some View {
        Form {
            Section {
                Picker("服务商", selection: $vendor) {
                    ForEach(ChatVendor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.onChange(of: vendor) { _, new in
                    if profile?.vendor == new {
                        address = profile?.address ?? new.address
                        model = profile?.model ?? new.model
                    } else { address = new.address; model = new.model }
                    key = ""
                    message = nil
                }
                if vendor == .custom {
                    TextField("https://…/v1/chat/completions", text: $address, axis: .vertical)
                        .autocorrectionDisabled()
                        .onChange(of: address) { _,_ in key = "" }
                } else { Text(address).font(.caption).foregroundStyle(.secondary) }
                TextField("模型 ID", text: $model).autocorrectionDisabled()
                SecureField(canReuseKey ? "已保存密钥，留空沿用" : "API Key", text: $key)
                Button("保存到本机钥匙串") { save() }
            } header: { Text("摘要接口") } footer: {
                Text("使用兼容 Chat Completions 的 HTTPS 完整地址。仅保存一组配置，更换地址需重新输入密钥。OpenAI API 需要单独的 API 密钥。")
            }
            if let profile {
                Section {
                    Text(profile.vendor.rawValue + " · " + profile.model)
                    Text(profile.address).font(.caption).textSelection(.enabled)
                    if test != nil {
                        ProgressView("正在测试")
                        Button("取消测试") { test?.cancel(); test = nil }
                    } else {
                        Button("发送测试文字验证已保存配置") { check(profile) }
                        Button("断开并删除密钥", role: .destructive) { removing = true }
                    }
                } header: { Text("使用中的配置") } footer: {
                    Text("测试仅发送固定文字「今天散步十分钟。」和摘要指令，可能计费。不会读取记录。")
                }
            }
            if let message { Text(message).font(.callout) }
            Section("外部照片分析") {
                NavigationLink("标签提示词") { PromptSettings() }
                Text("照片详情中，单击 AI 查看并补充要求，双击直接向已保存的接口发送当前照片副本、记录说明和匹配提示词，可能计费。长文需分段确认。本机自动分析不调用此接口。")
            }
            Section("数据范围") {
                Text("只有在详情中双击发送或预览确认后，才会发送预览的文字和选中的照片副本。图文整理需使用支持图片输入的模型。原始音频和其他附件留在本机。请先核对服务商对数据的保存、使用和删除政策。")
            }
        }
        .pageTitle("AI 摘要接口")
        .task {
            do {
                profile = try ProfileStore.read()
                if let profile { vendor = profile.vendor; address = profile.address; model = profile.model }
            } catch { message = error.localizedDescription }
        }
        .onDisappear { test?.cancel(); key = "" }
        .confirmationDialog("从此设备删除摘要接口和密钥？", isPresented: $removing, titleVisibility: .visible) {
            Button("删除配置", role: .destructive) {
                do { try ProfileStore.remove(); profile = nil; key = ""; message = "配置已清除，已保存的摘要仍保留。" }
                catch { message = error.localizedDescription }
            }
        }
    }
    private func save() {
        let token = key.isEmpty && canReuseKey ? profile?.token ?? "" : key
        let updated = APIProfile(vendor: vendor, address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                 model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                                 token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            try ProfileStore.write(updated)
            test?.cancel()
            test = nil
            profile = updated
            key = ""
            message = "已保存。可在记录详情中生成 AI 摘要。"
        } catch { message = error.localizedDescription }
    }
    private func check(_ profile: APIProfile) {
        message = nil
        test = Task {
            defer { if !Task.isCancelled { test = nil } }
            do {
                let result = try await ChatAPI(profile: profile).summarize("今天散步十分钟。")
                if !Task.isCancelled { message = "连接成功 · " + result.model }
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}

struct SendPreview: View {
    let event: LifeEvent
    let base: Analysis?
    #if os(macOS)
    var direct = false
    #else
    var quickTarget: APIProfile? = nil
    private var direct: Bool { quickTarget != nil }
    #endif
    @AppStorage("photoPromptRules") private var rules = Data()
    @State private var extra = ""
    @State private var started = false
    @State private var allowQuick = true
    @State private var draft = ""
    @State private var answer: Answer?
    private struct Answer {
        let response: ChatResult
        let host: String
        let range: Range<Int>
    }
    private var record: ProcessingRecord? { library.service.records[event.id] }
    private var prompt: String {
        let tags = record?.visiblePhoto(for: event)?.insights.categories ?? []
        return PhotoPrompt.compose(tags: tags, rules: PhotoPrompt.rules(rules), extra: extra)
    }
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var profile: APIProfile?
    @State private var issue: String?
    @State private var operation: Task<Void,Never>?
    @State private var section = 0
    @State private var consent = false
    @State private var includePhoto = true
    @State private var photo: SummaryPhoto?
    private var wantsPhoto: Bool { event.isPhoto && includePhoto }
    private var ready: Bool {
        if record?.hasActiveJob == true || (wantsPhoto && extra.count > 1000) { return false }
        return wantsPhoto ? photo != nil : !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var content: String { [event.text,base?.transcript ?? ""].filter { !$0.isEmpty }.joined(separator: "\n") }
    private var count: Int { max(1,(content.count + 11999) / 12000) }
    private var excerpt: String { String(content.dropFirst(section * 12000).prefix(12000)) }
    var body: some View {
        NavigationStack {
            Form {
                if direct && photo == nil && (!started || profile != nil) && issue == nil {
                    ProgressView("正在本机准备照片")
                } else if let answer {
                    PhotoResultEditor(text: $draft, saving: operation != nil) { save(answer) }
                    Text(answer.host + " · " + answer.response.model).font(.caption)
                } else if operation != nil && wantsPhoto {
                    ProgressView("正在调用外部 AI")
                } else if let profile {
                    Section("接收方") {
                        Text(profile.vendor.rawValue + " · " + profile.model).font(.headline)
                        Text(profile.address).font(.caption).textSelection(.enabled)
                    }
                    if wantsPhoto {
                        Section {
                            DisclosureGroup("本次预设提示词") {
                                Text(verbatim: PhotoPrompt.compose(tags: record?.visiblePhoto(for: event)?.insights.categories ?? [],
                                                                  rules: PhotoPrompt.rules(rules), extra: "")).font(.callout)
                            }
                            TextField("附加要求（可选）", text: $extra, axis: .vertical).lineLimit(2...6)
                                .onChange(of: extra) { _, _ in consent = false }
                            if extra.count > 1000 { Text("附加要求最多 1000 字").foregroundStyle(.red) }
                        } header: { Text("外部 AI · 场景、活动、拍摄动机与想法") }
                    }
                    if event.isPhoto {
                        Section {
                            if !content.isEmpty {
                                Toggle("同时发送照片", isOn: $includePhoto)
                                    .onChange(of: includePhoto) { _, _ in consent = false }
                            }
                            if wantsPhoto {
                                if let photo, let preview = previewImage(photo.jpeg) {
                                    preview.resizable().scaledToFit().accessibilityLabel("本次发送的图片")
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(photo.jpeg.count), countStyle: .file))
                                        .font(DS.meta)
                                } else if issue == nil { ProgressView("正在本机生成图片副本") }
                            }
                        } header: { Text("本次图片") } footer: {
                            if wantsPhoto {
                                Text("将发送上方 JPEG 副本，最长边 1600 像素，不附带原始定位信息。画面可能含人脸、地址或私密文字。需要支持图片的模型，每次发送都会附图。")
                            }
                        }
                    }
                    Section {
                        if count > 1 {
                            Picker("本次发送范围", selection: $section) {
                                ForEach(0..<count, id: \.self) { i in Text("第 \(i+1) / \(count) 部分").tag(i) }
                            }.onChange(of: section) { _,_ in consent = false }
                        }
                        Text(verbatim: excerpt.isEmpty ? "没有附加说明" : excerpt).textSelection(.enabled)
                    } header: { Text("将发送的记录文字 · \(excerpt.count) 字") } footer: {
                        Text("另附整理指令。只发送本页，长记录可逐段处理。可能产生 API 费用。取消不能撤回已发出的数据。")
                    }
                    if record?.hasActiveJob == true { Text("本机解析中，完成后请重新打开。") }
                    Toggle("已了解该服务的数据保留政策，同意仅本次发送", isOn: $consent).disabled(!ready)
                    Button(wantsPhoto ? "发送图片与说明并整理" : "发送并生成摘要") { send(profile) }.disabled(!consent || !ready)
                } else {
                    Text("请在「设置 → AI 摘要接口」中配置模型和密钥。照片分析需要支持图片输入的模型。")
                }
                if let issue { Text(issue).foregroundStyle(.red) }
                if operation != nil && !wantsPhoto { ProgressView("正在生成摘要") }
            }.disabled(operation != nil)
            .pageTitle(answer == nil ? (operation == nil ? "发送前确认" : "外部 AI") : "核对结果")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { operation?.cancel(); dismiss() }
                }
            }
            .task {
                do {
                    guard !started else { return }
                    started = true
                    profile = try ProfileStore.read()
                    #if os(iOS)
                    if direct && profile == nil { issue = "配置已变更，请重新打开。" }
                    allowQuick = allowQuick && profile == quickTarget
                    #endif
                    if event.isPhoto && profile != nil {
                        let bytes = try await library.journal.original(event)
                        let prepared = try await Task.detached { try SummaryPhoto(original: bytes) }.value
                        try Task.checkCancellation()
                        guard previewImage(prepared.jpeg) != nil else { throw APIError.image }
                        photo = prepared
                        if direct, allowQuick, let profile, count == 1, phase == .active, ready {
                            consent = true
                            send(profile)
                        }
                    }
                } catch { if !Task.isCancelled { issue = error.localizedDescription } }
            }
            .onDisappear { operation?.cancel() }
            .onChange(of: phase) { _, state in
                if state == .background { operation?.cancel(); consent = false; allowQuick = false }
            }
        }
    }
    private func send(_ profile: APIProfile) {
        guard consent, ready, operation == nil, phase == .active else { return }
        let attachment = wantsPhoto ? photo : nil
        let instruction = wantsPhoto ? prompt : nil
        let text = excerpt
        let start = section * 12000
        issue = nil
        consent = false
        operation = Task {
            defer { operation = nil }
            do {
                let host = try profile.endpoint().host ?? profile.vendor.rawValue
                guard try ProfileStore.read() == profile, await library.journal.events.contains(event),
                      await library.journal.processing[event.id]?.latest(for: event) == base,
                      await library.journal.processing[event.id]?.hasActiveJob != true
                else { throw AnalysisFailure.stale }
                try Task.checkCancellation()
                guard phase == .active else { return }
                let stillCurrent = ProfileStore.responseCheck(for: profile)
                let response = try await ChatAPI(profile: profile).summarize(text, photo: attachment, prompt: instruction)
                try Task.checkCancellation()
                guard try stillCurrent() else { throw AnalysisFailure.stale }
                if attachment != nil {
                    draft = response.text
                    answer = Answer(response: response, host: host, range: start..<(start + text.count))
                    return
                }
                try await library.journal.storeSummary(event: event, base: base, response: response,
                                                        host: host, range: start..<(start + text.count), includedPhoto: attachment != nil)
                await library.service.reload()
                dismiss()
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
    private func save(_ answer: Answer) {
        guard operation == nil else { return }
        issue = nil
        let value = draft
        operation = Task {
            defer { operation = nil }
            do {
                try await library.journal.storeSummary(event: event, base: base, response: answer.response,
                    host: answer.host, range: answer.range, includedPhoto: true, photoDraft: value)
                await library.service.reload()
                dismiss()
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
