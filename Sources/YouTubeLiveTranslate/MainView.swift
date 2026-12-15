import SwiftUI

struct MainView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettings
    let onResetOverlay: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
            Divider()
            if viewModel.showPermissionBar {
                PermissionDragCardView(viewModel: viewModel, compact: true)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.3))
                Divider()
            }
            if let errorBanner = viewModel.errorBanner {
                errorStrip(message: errorBanner)
                Divider()
            }
            livePreviewCard
            Divider()
            transcriptSection
            Divider()
            bottomStatusBar
        }
        .frame(minWidth: 800, minHeight: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        .attachAppleTranslation(hub: viewModel.appleTranslationHub)
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            SettingsView(viewModel: viewModel, settings: settings, onResetOverlay: onResetOverlay)
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                // Start / Stop Button
                Button {
                    viewModel.toggleListening()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: viewModel.isListening ? "stop.circle.fill" : "play.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                        Text(viewModel.isListening ? "停止监听" : "开始实时翻译")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(viewModel.isListening ? Color.red : Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isTransitioning)

                // Audio Level Meter (isolated ObservableObject so audio frames don't re-render whole view)
                AudioLevelMeterView(meter: viewModel.audioMeter, isListening: viewModel.isListening)
                    .frame(width: 96, height: 22)

                Spacer()

                // Quick Demo Test Button
                Button {
                    viewModel.runQuickTestSentence()
                } label: {
                    Label("试译例句", systemImage: "sparkles")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .help("用一句英文直接测试当前翻译引擎效果")

                // Floating Overlay Toggle
                Button {
                    settings.showFloatingOverlay.toggle()
                } label: {
                    Label(
                        settings.showFloatingOverlay ? "隐藏悬浮条" : "显示悬浮条",
                        systemImage: settings.showFloatingOverlay ? "rectangle.inset.bottomleft.filled" : "rectangle.dashed"
                    )
                    .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)

                if settings.overlayClickThrough {
                    Button {
                        settings.overlayClickThrough = false
                    } label: {
                        Label("解锁悬浮条", systemImage: "lock.open.fill")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }

                // Permission Drag Bar Toggle
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.showPermissionBar.toggle()
                    }
                    viewModel.refreshPermissionStatus()
                } label: {
                    Label(
                        "权限拖动条",
                        systemImage: viewModel.hasScreenCapturePermission ? "checkmark.shield" : "shield.lefthalf.filled"
                    )
                    .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(viewModel.hasScreenCapturePermission ? nil : .orange)
                .help("展开或收起权限拖动条，可直接拖进系统设置")

                // Settings
                Button {
                    viewModel.showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 14))
                }
                .buttonStyle(.bordered)
                .help("翻译引擎与字幕样式设置")
            }

            HStack(spacing: 12) {
                // Audio Source Picker
                HStack(spacing: 6) {
                    Text("声音来源")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)

                    Menu {
                        Button("全部系统声音（推荐）") {
                            viewModel.selectedSource = .systemAudio
                        }
                        Button("麦克风收音") {
                            viewModel.selectedSource = .microphone
                        }
                        if !viewModel.runningApps.isEmpty {
                            Divider()
                            ForEach(viewModel.runningApps.prefix(15)) { app in
                                Button(app.isLikelyBrowser ? "🌐 \(app.name)" : app.name) {
                                    viewModel.selectedSource = .app(bundleID: app.id, name: app.name)
                                }
                            }
                        }
                        Divider()
                        Button("刷新软件列表") {
                            Task { await viewModel.refreshRunningApps() }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "speaker.wave.2")
                                .font(.system(size: 11))
                            Text(viewModel.selectedSource.displayName)
                                .lineLimit(1)
                        }
                        .font(.system(size: 12))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .disabled(viewModel.isListening)
                }

                // Translation Engine Picker (clean menu supporting all 5 engines)
                HStack(spacing: 6) {
                    Text("翻译方式")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)

                    Menu {
                        ForEach(TranslationEngine.allCases) { engine in
                            Button {
                                settings.selectedEngine = engine
                            } label: {
                                HStack {
                                    Text("\(engine.displayName)（\(engine.shortBadge)）")
                                    if settings.selectedEngine == engine {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "globe")
                                .font(.system(size: 11))
                            Text(settings.selectedEngine.displayName)
                                .font(.system(size: 12, weight: .medium))
                            Text("· \(settings.selectedEngine.shortBadge)")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                }

                Spacer()

                // Display Mode Picker
                Picker("", selection: $settings.displayMode) {
                    ForEach(SubtitleDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 108)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    // MARK: - Error Banner

    private func errorStrip(message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundColor(.primary)
                .lineLimit(2)
            Spacer()
            if message.contains("屏幕与系统音频") {
                Button("去系统设置开启") {
                    viewModel.openScreenRecordingSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else if message.contains("语音识别") {
                Button("去系统设置开启") {
                    viewModel.openSpeechRecognitionSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else if message.contains("密钥") {
                Button("填写密钥") {
                    viewModel.showSettingsSheet = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Button {
                viewModel.errorBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    // MARK: - Live Subtitle Preview

    private var livePreviewCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.isListening ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                    Text(viewModel.isListening ? "当前实时字幕" : "当前字幕预览")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text(settings.selectedEngine.shortBadge)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundColor(.accentColor)
                    .clipShape(Capsule())
            }

            let previewEN = !viewModel.liveEnglish.isEmpty ? viewModel.liveEnglish : viewModel.displayEnglish
            let previewZH = (!viewModel.liveEnglish.isEmpty && !viewModel.liveChinese.isEmpty)
                ? viewModel.liveChinese
                : viewModel.displayChinese

            if previewEN.isEmpty && previewZH.isEmpty {
                Text("打开 YouTube 播放英文视频，点击上方「开始实时翻译」，双语字幕会同时出现在这里和屏幕悬浮条上。也可以先点「试译例句」体验效果。")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    if settings.displayMode != .englishOnly {
                        Text(previewZH.isEmpty ? "正在翻译…" : previewZH)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.primary)
                            .textSelection(.enabled)
                    }
                    if settings.displayMode != .chineseOnly {
                        Text(previewEN)
                            .font(.system(size: 13.5))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
    }

    // MARK: - Bilingual History List

    private var transcriptSection: some View {
        VStack(spacing: 0) {
            // History Toolbar
            HStack(spacing: 10) {
                Text("双语字幕记录（\(viewModel.entries.count) 句）")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    TextField("搜索中英文记录…", text: $viewModel.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 170)
                    if !viewModel.searchText.isEmpty {
                        Button {
                            viewModel.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button("复制全部") {
                    viewModel.copyAllTranscript()
                }
                .controlSize(.small)
                .disabled(viewModel.entries.isEmpty)

                Menu("导出") {
                    Button("导出为双语笔记 (.md)") {
                        viewModel.exportTranscript(asSRT: false)
                    }
                    Button("导出为双语字幕文件 (.srt)") {
                        viewModel.exportTranscript(asSRT: true)
                    }
                }
                .controlSize(.small)
                .disabled(viewModel.entries.isEmpty)

                Button("清空") {
                    viewModel.clearHistory()
                }
                .controlSize(.small)
                .disabled(viewModel.entries.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider()

            if viewModel.filteredEntries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 34))
                        .foregroundColor(.secondary.opacity(0.5))
                    Text(viewModel.entries.isEmpty ? "暂停或结束后，所有识别过的双语字幕都会保留在这里" : "没有找到包含“\(viewModel.searchText)”的字幕")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(viewModel.filteredEntries) { entry in
                                TranscriptRowView(
                                    entry: entry,
                                    displayMode: settings.displayMode,
                                    onCopy: { viewModel.copyEntry(entry) },
                                    onRetranslate: { viewModel.retranslateEntry(entry) }
                                )
                                .id(entry.id)
                            }
                        }
                        .padding(14)
                    }
                    .onChange(of: viewModel.entries.count) { _, _ in
                        if viewModel.searchText.isEmpty, let lastID = viewModel.entries.last?.id {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Bottom Status Bar

    private var bottomStatusBar: some View {
        HStack(spacing: 14) {
            Label(viewModel.speechStatus, systemImage: "waveform")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)

            Text("·")
                .foregroundColor(.secondary)

            Label(viewModel.translatorStatus, systemImage: "character.book.closed")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .lineLimit(1)

            Spacer()

            if let ms = viewModel.lastLatencyMs {
                Text("翻译耗时 \(ms) ms")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }
}

struct TranscriptRowView: View {
    let entry: TranscriptEntry
    let displayMode: SubtitleDisplayMode
    let onCopy: () -> Void
    let onRetranslate: () -> Void
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(entry.formattedTime)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundColor(.secondary)

                if !entry.engineName.isEmpty {
                    Text(entry.engineName)
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12))
                        .foregroundColor(.secondary)
                        .clipShape(Capsule())
                }

                if let ms = entry.latencyMs {
                    Text("\(ms)ms")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundColor(.secondary.opacity(0.8))
                }

                Spacer()

                if isHovering {
                    HStack(spacing: 6) {
                        Button("用当前方式重译") {
                            onRetranslate()
                        }
                        .font(.system(size: 11))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button {
                            onCopy()
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("复制这一条")
                    }
                }
            }

            if displayMode != .englishOnly {
                if entry.isTranslating {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("翻译中…")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                } else if !entry.chinese.isEmpty {
                    Text(entry.chinese)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.primary)
                        .textSelection(.enabled)
                } else if let err = entry.errorNote {
                    Text("翻译未完成：\(err)")
                        .font(.system(size: 12.5))
                        .foregroundColor(.orange)
                }
            }

            if displayMode != .chineseOnly {
                Text(entry.english)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(isHovering ? 0.9 : 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(isHovering ? 0.14 : 0.06), lineWidth: 1)
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

struct AudioLevelMeterView: View {
    @ObservedObject var meter: AudioMeterModel
    let isListening: Bool

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<10, id: \.self) { idx in
                let threshold = Float(idx + 1) / 10.0
                let active = isListening && meter.level >= threshold * 0.85
                RoundedRectangle(cornerRadius: 2)
                    .fill(barColor(index: idx, active: active))
                    .frame(width: 5, height: active ? CGFloat(8 + idx * 1) : 6)
                    .animation(.easeOut(duration: 0.08), value: active)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(isListening ? "声音电平指示：跳动表示正在收到声音" : "未开始监听")
    }

    private func barColor(index: Int, active: Bool) -> Color {
        guard active else { return Color.secondary.opacity(0.22) }
        if index >= 8 { return .orange }
        if index >= 5 { return .green }
        return .teal
    }
}
