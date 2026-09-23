import AppKit
import AskDroidKit
import Foundation

@main
enum AskDroidScreenshotsMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let arguments = CommandLine.arguments.dropFirst()
        let review = arguments.contains("--review")
        let dest = arguments.first { !$0.hasPrefix("--") }
            ?? FileManager.default.currentDirectoryPath + "/docs/screenshots"
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                ScreenshotRender.write(to: URL(fileURLWithPath: dest, isDirectory: true), includeReviewScenes: review)
            }
        } else {
            DispatchQueue.main.sync {
                ScreenshotRender.write(to: URL(fileURLWithPath: dest, isDirectory: true), includeReviewScenes: review)
            }
        }
    }
}
