import SwiftUI
import AppKit

enum AppIdentity {
    static let repository = URL(string: "https://github.com/polo-aoi/AoiStitcher-Mac")!
    static let authorPage = URL(string: "https://github.com/polo-aoi")!
    static let wechatID = "Mallooooooooy"
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.0"
    }
}

struct AboutView: View {
    @AppStorage("colorSchemeStyle") private var theme = AppPreferences.defaultTheme
    @State private var copied = false
    @State private var showingCoffeeCodes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("AoiStitcher").font(.title.weight(.semibold))
                    Text("版本 \(AppIdentity.version) · 免费开源")
                        .font(.callout).foregroundStyle(AppPalette.secondaryText)
                }
            }
            Text("在 Mac 上选片、分组，把喜欢的照片拼成一张图。")
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("关于作者").font(.headline)
                Text("你好，我是 Aoi。我住在小县城，在化工厂倒班。下班后，我喜欢拍照，也在自学用 AI 写代码。")
                Text("AoiStitcher 是我自费开发的拼图工具。拼图时遇到不顺手的地方，欢迎告诉我。每条建议我都会认真看，再用业余时间一点点改进。")
                contact
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    Text("如果你喜欢 AoiStitcher，欢迎")
                    Link(destination: AppIdentity.repository) {
                        HStack(spacing: 3) {
                            Text("在 GitHub 上点个免费的星标")
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }
                    .help("打开 AoiStitcher 的 GitHub 仓库")
                    .accessibilityIdentifier("about-repository")
                }
                HStack(spacing: 0) {
                    Text("如果它帮到了你，也可以")
                    Button("请我喝杯咖啡") { showingCoffeeCodes = true }
                        .help("查看支付宝和微信收款码")
                        .accessibilityIdentifier("about-coffee")
                    Text("。")
                }
            }
            .font(.callout)
            .foregroundStyle(AppPalette.secondaryText)
            .buttonStyle(SettingsLink())
        }
        .font(.body)
        .lineSpacing(3)
        .foregroundStyle(AppPalette.text)
        .padding(26).frame(width: 490)
        .background(AppPalette.background)
        .preferredColorScheme(AppPalette.preferredScheme(theme))
        .sheet(isPresented: $showingCoffeeCodes) {
            CoffeeCodesView()
        }
    }

    private var contact: some View {
        HStack(spacing: 8) {
            Text("微信：\(AppIdentity.wechatID)").textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(AppIdentity.wechatID, forType: .string)
            } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                .buttonStyle(.borderless).help(copied ? "已复制微信号" : "复制微信号")
                .accessibilityLabel(copied ? "已复制微信号" : "复制微信号")
            Spacer()
            Link("作者 GitHub 主页", destination: AppIdentity.authorPage)
                .buttonStyle(SettingsLink())
        }
        .font(.callout)
        .foregroundStyle(AppPalette.secondaryText)
    }
}

struct CoffeeCodesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("请我喝杯咖啡").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 20) {
                code("支付宝", asset: "AlipaySupport")
                code("微信", asset: "WeChatSupport")
            }
            HStack {
                Text("用手机扫码，金额随意。谢谢你的支持！")
                    .font(.callout).foregroundStyle(AppPalette.secondaryText)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.appSecondary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .foregroundStyle(AppPalette.text)
        .padding(24)
        .background(AppPalette.background)
    }

    private func code(_ method: String, asset: String) -> some View {
        VStack(spacing: 10) {
            Text(method).font(.headline)
            // 41 modules plus a 5-module quiet zone on each side, at 4 pt per module.
            Image(asset).renderingMode(.original).resizable().interpolation(.none)
                .frame(width: 204, height: 204)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("\(method)收款二维码")
        }
    }
}
