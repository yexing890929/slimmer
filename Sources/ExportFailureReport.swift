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
    @State private var detailsHeight: CGFloat = 106

    private static let failureIcon = Bundle.main
        .url(forResource: "ExportReportFailure", withExtension: "svg", subdirectory: "Interface")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let icon = Self.failureIcon {
                    Image(nsImage: icon)
                        .renderingMode(.template)
                        .foregroundStyle(Palette.failure)
                        .background { StatusSymbolBackground(diameter: 18) }
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.custom("PingFangSC-Regular", size: 16))
                    .foregroundStyle(Palette.primary)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(height: 24)

            ScrollView {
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
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    detailsHeight = min(226, max(106, ceil(height)))
                }
            }
            .frame(height: detailsHeight)
            .padding(.leading, 36)

            Button(action: dismiss) {
                Text("我知道了")
                    .font(.custom("PingFangSC-Regular", size: 12))
                    .frame(width: 96, height: 38)
            }
            .buttonStyle(WorkspaceControlStyle(.action))
            .keyboardShortcut(.defaultAction)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(width: 460)
        .presentationBackground(Palette.raisedSurface)
        .presentationCornerRadius(24)
    }
}
