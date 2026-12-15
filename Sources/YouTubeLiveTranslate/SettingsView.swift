import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettings
    let onResetOverlay: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("设置")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            Divider()

            Form {
                Section("翻译方式说明") {
                    Picker("默认翻译引擎", selection: $settings.selectedEngine) {
                        ForEach(TranslationEngine.allCases) { engine in
                            Text("\(engine.displayName)（\(engine.shortBadge)）").tag(engine)
                        }
                    }

                    Text(settings.selectedEngine.descriptionText)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    Toggle("说话过程中实时刷新中文预览（更低延迟）", isOn: $settings.liveTranslatePartial)
                }

                Section("悬浮字幕条外观") {
                    HStack {
                        Text("字号大小")
                        Slider(value: $settings.overlayFontSize, in: 15...34, step: 1)
                        Text("\(Int(settings.overlayFontSize)) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }

                    HStack {
                        Text("背景深浅")
                        Slider(value: $settings.overlayOpacity, in: 0.35...0.96, step: 0.02)
                        Text("\(Int(settings.overlayOpacity * 100))%")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }

                    Toggle("锁定悬浮条（鼠标穿透不遮挡点按视频）", isOn: $settings.overlayClickThrough)

                    Button("恢复悬浮条默认位置") {
                        onResetOverlay()
                    }
                }

                Section("DeepSeek 接口（可选，不填也能离线用）") {
                    SecureField("密钥（仅选择 DeepSeek 时需要）", text: $settings.deepSeekAPIKey)
                    TextField("接口地址", text: $settings.deepSeekBaseURL)
                    TextField("模型名称", text: $settings.deepSeekModel)
                    Text("提示：如果只用 Argos 离线模型或 Mac 自带翻译，这里完全不用填。")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }

                Section("Mac 系统权限（拖动即可添加）") {
                    PermissionDragCardView(viewModel: viewModel, compact: false)
                    Text("监听浏览器里的 YouTube 声音只需开启「屏幕与系统音频录制」；如果使用麦克风收音，拖进「麦克风」设置页开启即可。")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: 540)
    }
}
