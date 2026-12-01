import AppKit
import SoundLoaderCore
import SwiftUI

@main
struct SoundLoaderApp: App {
    static let repositoryURL = URL(string: "https://github.com/bimthebam/w55u-soundloader-mac")!

    @State private var model = LoaderModel()

    var body: some Scene {
        Window("Sound Loader", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 640, minHeight: 420)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Sound Loader", action: Self.showAboutPanel)
            }
            CommandGroup(replacing: .help) {
                Link("Sound Loader on GitHub", destination: Self.repositoryURL)
            }
        }
    }

    /// Standard about panel with a clickable link to the repository.
    @MainActor
    static func showAboutPanel() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let credits = NSMutableAttributedString(
            string: String(localized: "Writes sounds to W55U01 sound modules.") + "\n",
            attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        credits.append(NSAttributedString(
            string: repositoryURL.absoluteString.replacingOccurrences(of: "https://", with: ""),
            attributes: [.font: font, .link: repositoryURL, .paragraphStyle: style]))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }
}
