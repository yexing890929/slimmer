import AppKit
import SwiftUI

struct AboutProductPanel: View {
    let close: () -> Void

    private static let icon = artwork("AboutIcon")
    private static let wordmark = artwork("AboutWordmark")
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    var body: some View {
        VStack(spacing: 0) {
            Text("关于产品")
                .font(.custom("PingFangSC-Medium", size: 14))
                .accessibilityAddTraits(.isHeader)
                .frame(height: 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)
                .overlay(alignment: .topTrailing) {
                    WorkspacePanelCloseButton(action: close)
                        .padding(4)
                }

            VStack(spacing: 0) {
                if let icon = Self.icon {
                    Image(nsImage: icon).accessibilityHidden(true)
                }
                VStack(spacing: 12) {
                    if let wordmark = Self.wordmark {
                        Image(nsImage: wordmark)
                            .renderingMode(.template)
                            .accessibilityLabel("Slimmer")
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("版本").font(.custom("PingFangSC-Regular", size: 12))
                        if let version = Self.version {
                            Text(verbatim: version).font(.system(size: 12))
                        }
                    }
                    .foregroundStyle(Palette.secondary)
                    .frame(height: 16)
                    .accessibilityElement(children: .combine)
                }
                .padding(.top, 20)

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: "Copyright © 2026").font(.system(size: 11))
                    Text("夜行， 保留一切权利。").font(.custom("PingFangSC-Regular", size: 11))
                }
                .foregroundStyle(Palette.secondary)
                .padding(.top, 40)
                .accessibilityElement(children: .combine)
            }
            .padding(.top, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 232, alignment: .top)
        }
        .foregroundStyle(Palette.primary)
        .frame(width: 400)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 16))
    }

    private static func artwork(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Interface")
            .flatMap(NSImage.init(contentsOf:))
    }
}
