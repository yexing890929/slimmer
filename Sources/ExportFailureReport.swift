import AppKit
import SwiftUI

struct ExportFailure: Identifiable {
    let file: URL
    let reason: String

    var id: URL { file }
}

struct ExportFailureReport: View {
    let title: String
    let failures: [ExportFailure]
    let dismiss: () -> Void
    // The header and footer take 52 pt and 70 pt of the 360 pt limit.
    private let maxDetailsHeight: CGFloat = 238

    private static let failureIcon = Bundle.main
        .url(forResource: "ExportReportFailure", withExtension: "svg", subdirectory: "Interface")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let icon = Self.failureIcon {
                    Image(nsImage: icon)
                        .renderingMode(.template)
                        .foregroundStyle(Palette.failure)
                        .background { StatusSymbolBackground(diameter: 16) }
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.custom("PingFangSC-Medium", size: 16))
                    .foregroundStyle(Palette.primary)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(height: 24)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            ViewThatFits(in: .vertical) {
                details
                ScrollView {
                    details
                }
                .frame(height: maxDetailsHeight)
            }
            .frame(maxHeight: maxDetailsHeight)
            .padding(.leading, 48)
            .padding(.trailing, 20)

            Button(action: dismiss) {
                Text("我知道了")
                    .font(.custom("PingFangSC-Regular", size: 12))
                    .frame(width: 96, height: 38)
            }
            .buttonStyle(WorkspaceControlStyle(.action, cornerRadius: 28, showsShadow: false))
            .keyboardShortcut(.defaultAction)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
        .onExitCommand(perform: dismiss)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(failures) { failure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(failure.file.lastPathComponent)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Palette.primary)
                        .frame(minHeight: 20, alignment: .leading)
                    Text(failure.reason)
                        .font(.custom("PingFangSC-Regular", size: 14))
                        .foregroundStyle(Palette.secondary)
                        .frame(minHeight: 20, alignment: .leading)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
