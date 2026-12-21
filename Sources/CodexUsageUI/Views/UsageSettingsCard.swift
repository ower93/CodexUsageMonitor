import SwiftUI

struct UsageSettingsCard: View {
    @Binding var showUsageSummary: Bool
    @Binding var showRecentTasks: Bool
    @Binding var showAPICost: Bool
    @Binding var language: AppLanguage
    let tuning: GlassTuning
    @Binding var quotaSelection: String
    let quotaOptions: [UsagePeriod]
    let close: () -> Void

    @AppStorage("display.privacyMode") private var privacyMode = true

    @State private var launchAtLoginState = LaunchAtLoginService.state
    @State private var launchAtLoginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button(action: close) {
                    Image(systemName: "chevron.left").frame(width: 18, height: 18)
                }
                .panelButton().accessibilityLabel(language.closeSettings).help(language.closeSettings)
                Text(language.settingsTitle).font(UsageDesign.font(19, weight: .medium, language: language))
                Spacer()
                Button(language.text("Done", "完成"), action: close)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.padding(5)

            HStack {
                Text(language.cardsSection).foregroundStyle(.secondary)
                Spacer()
                Button(language.showAll) {
                    showUsageSummary = true
                    showRecentTasks = true
                    showAPICost = true
                }.buttonStyle(.link)
            }.padding(.horizontal, 8)
            group {
                toggle(language.usageSummaryCard, "gauge.with.dots.needle.67percent", $showUsageSummary)
                Divider()
                toggle(language.recentTasks, "waveform", $showRecentTasks)
                Divider()
                toggle(language.costCard, "dollarsign.circle", $showAPICost)
            }
            Text(language.generalSection).foregroundStyle(.secondary).padding(.horizontal, 8)
            group {
                HStack {
                    Label(language.languageSetting, systemImage: "globe")
                    Spacer()
                    Picker(language.languageSetting, selection: $language) {
                        ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }.frame(minHeight: 25)
                Divider()
                HStack {
                    let title = language.text("Menu quota", "菜单栏额度")
                    Label(title, systemImage: "menubar.rectangle")
                    Spacer()
                    Picker(title, selection: $quotaSelection) {
                        Text(language.text("Automatic", "自动")).tag("")
                        if !quotaSelection.isEmpty, !quotaOptions.contains(where: { $0.id == quotaSelection }) {
                            Text(language.text("Unavailable", "暂不可用")).tag(quotaSelection)
                        }
                        ForEach(quotaOptions) { Text($0.title).tag($0.id) }
                    }.labelsHidden().frame(maxWidth: 178)
                }.frame(minHeight: 25)
                Divider()
                toggle(language.text("Hide chat names", "隐藏聊天名称"), "eye.slash", $privacyMode)
                Divider()
                toggle(language.launchAtLogin, "power", launchAtLoginBinding)
                if launchAtLoginState == .requiresApproval {
                    HStack {
                        Text(language.approvalRequired)
                        Spacer()
                        Button(language.openSettings) { LaunchAtLoginService.openSystemSettings() }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                if let launchAtLoginError {
                    Text(launchAtLoginError).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(UsageDesign.font(13, language: language))
        .onAppear { launchAtLoginState = LaunchAtLoginService.state }
    }

    private func group(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 8, content: content)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(GlassCardBackground(tuning: tuning))
    }

    private func toggle(_ title: String, _ symbol: String, _ binding: Binding<Bool>) -> some View {
        HStack {
            Label(title, systemImage: symbol).accessibilityHidden(true)
            Spacer(minLength: 8)
            Toggle(title, isOn: binding).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .frame(minHeight: 25)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginState.isOn },
            set: { newValue in
                do {
                    launchAtLoginState = try LaunchAtLoginService.setEnabled(newValue)
                    launchAtLoginError = nil
                } catch {
                    launchAtLoginState = LaunchAtLoginService.state
                    launchAtLoginError = language.settingsFailure(error.localizedDescription)
                }
            }
        )
    }
}
