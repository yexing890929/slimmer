import AppKit
import SwiftUI

enum FeedbackEmail {
    static let recipient = "fywdream@gmail.com"
    static let subject = "Slimmer 使用反馈"

    static var body: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "你好，我想反馈一下 Slimmer 的使用体验。",
            "",
            "描述： 【问题或建议】",
            "",
            "",
            "",
            "期望： 【想要的效果】",
            "",
            "",
            "",
            String(repeating: "-", count: 57)
        ]
        if let version {
            lines.append("Slimmer 版本： \(version)")
        }
        lines.append("macOS 版本： \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        return lines.joined(separator: "\n")
    }

    static var mailURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = recipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body.replacingOccurrences(of: "\n", with: "\r\n"))
        ]
        return components.url
    }

    static var template: String {
        "收件人：\(recipient)\n主题：\(subject)\n\n\(body)"
    }

    @MainActor
    static func openDraft() async -> Bool {
        let workspace = NSWorkspace.shared
        guard let url = mailURL, workspace.urlForApplication(toOpen: url) != nil else { return false }
        do {
            _ = try await workspace.open(url, configuration: .init())
            return true
        } catch {
            return false
        }
    }

    @MainActor
    static func copyTemplate() -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(template, forType: .string)
    }
}

struct FeedbackFallbackPanel: View {
    let close: () -> Void
    @State private var copied: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(copied == false ? "无法复制反馈信息" : "已复制反馈邮箱及反馈模板")
                .font(.custom("PingFangSC-Medium", size: 14))
                .foregroundStyle(Palette.primary)
                .frame(height: 20)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 12)
            Text(copied == false
                 ? "未检测到邮件客户端，复制反馈信息失败，请重试。"
                 : "未检测到邮件客户端，已复制反馈邮箱及反馈模板至剪贴板，你可在网页邮箱中发送。")
                .font(.custom("PingFangSC-Regular", size: 14))
                .foregroundStyle(Palette.secondary)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)
            Button {
                if copied == false { copied = FeedbackEmail.copyTemplate() }
                else { close() }
            } label: {
                Text(copied == false ? "重试复制" : "我知道了")
                    .font(.custom("PingFangSC-Medium", size: 12))
                    .frame(width: 96, height: 38)
            }
            .buttonStyle(WorkspaceControlStyle(.action, cornerRadius: 28, showsShadow: false))
            .keyboardShortcut(.defaultAction)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(width: 400)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
        .onAppear {
            if copied == nil { copied = FeedbackEmail.copyTemplate() }
        }
        .onExitCommand(perform: close)
    }
}
