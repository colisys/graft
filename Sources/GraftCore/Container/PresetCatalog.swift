import Foundation

/// A curated Alpine package preset shown in the Graft app catalog.
public struct PresetApp: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let symbolName: String
    public let packages: [String]
    public let desktopHints: [String]

    public init(
        id: String,
        name: String,
        summary: String,
        symbolName: String,
        packages: [String],
        desktopHints: [String] = []
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.symbolName = symbolName
        self.packages = packages
        self.desktopHints = desktopHints.isEmpty ? [id] : desktopHints
    }
}

public enum PresetCatalog {
    public static let all: [PresetApp] = [
        PresetApp(
            id: "firefox",
            name: "Firefox",
            summary: "Mozilla 网页浏览器（Alpine community）",
            symbolName: "globe",
            packages: ["firefox"],
            desktopHints: ["firefox"]
        ),
        PresetApp(
            id: "chromium",
            name: "Chromium",
            summary: "开源 Chromium 浏览器（Alpine community）",
            symbolName: "globe.americas.fill",
            packages: ["chromium"],
            desktopHints: ["chromium"]
        ),
        PresetApp(
            id: "vlc",
            name: "VLC",
            summary: "跨平台媒体播放器（Alpine community）",
            symbolName: "play.rectangle.fill",
            packages: ["vlc"],
            desktopHints: ["vlc"]
        ),
        PresetApp(
            id: "gimp",
            name: "GIMP",
            summary: "图像编辑与合成工具（Alpine community）",
            symbolName: "photo.on.rectangle.angled",
            packages: ["gimp"],
            desktopHints: ["gimp"]
        ),
        PresetApp(
            id: "inkscape",
            name: "Inkscape",
            summary: "矢量图形编辑器（Alpine community）",
            symbolName: "scribble.variable",
            packages: ["inkscape"],
            desktopHints: ["inkscape"]
        ),
        PresetApp(
            id: "libreoffice",
            name: "LibreOffice",
            summary: "办公套件（Alpine community）",
            symbolName: "doc.text.fill",
            packages: ["libreoffice"],
            desktopHints: ["libreoffice"]
        ),
        PresetApp(
            id: "geany",
            name: "Geany",
            summary: "轻量级文本与代码编辑器（Alpine community）",
            symbolName: "chevron.left.forwardslash.chevron.right",
            packages: ["geany"],
            desktopHints: ["geany"]
        ),
        PresetApp(
            id: "mousepad",
            name: "Mousepad",
            summary: "轻量 GTK 文本编辑器（Alpine community）",
            symbolName: "text.alignleft",
            packages: ["mousepad"],
            desktopHints: ["mousepad"]
        ),
        PresetApp(
            id: "foot",
            name: "foot",
            summary: "原生 Wayland 终端模拟器（Alpine community）",
            symbolName: "terminal.fill",
            packages: ["foot"],
            desktopHints: ["foot"]
        ),
        PresetApp(
            id: "gtk3-demo",
            name: "GTK 3 Demo",
            summary: "GTK 3 控件与多窗口演示程序（Alpine main）",
            symbolName: "macwindow",
            packages: ["gtk+3.0-demo"],
            desktopHints: ["gtk3-demo", "gtk3-demo-application"]
        )
    ]

    public static func preset(for id: String) -> PresetApp? {
        all.first { $0.id == id }
    }
}
