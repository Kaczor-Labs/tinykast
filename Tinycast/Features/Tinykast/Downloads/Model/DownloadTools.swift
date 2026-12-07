import Foundation

extension ExternalTool {
    static let ytDlp = ExternalTool(name: "yt-dlp", installCommand: "brew install yt-dlp")
    static let ffmpeg = ExternalTool(name: "ffmpeg", installCommand: "brew install ffmpeg", versionArguments: ["-version"])
    static let aria2c = ExternalTool(name: "aria2c", installCommand: "brew install aria2")
}
