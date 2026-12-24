import SwiftUI
import UniformTypeIdentifiers
import LofyEngine

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    @State private var targeted = false

    var body: some View {
        let th = themes.theme
        Group {
            switch model.stage {
            case .idle: DropScreen(targeted: targeted)
            case .pickFormat: FormatScreen()
            case .console, .encoding, .done: ConsoleScreen()
            case .failed(let msg): FailedScreen(message: msg)
            }
        }
        .frame(width: 1060, height: 440)
        .background(ZStack { th.bg; WindowDragArea() })
        .overlay(Rectangle().stroke(th.border, lineWidth: 1))
        .foregroundColor(th.text)
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            guard !model.isEncoding, let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url = url { DispatchQueue.main.async { model.load(url) } }
            }
            return true
        }
    }
}

struct TitleBar: View {
    @EnvironmentObject var themes: ThemeStore
    var right: String = ""
    var body: some View {
        let th = themes.theme
        HStack {
            Text("▪ " + th.label("Lofy This!")).font(th.font(14, .bold)).foregroundColor(th.accent)
            Spacer()
            Text(right).font(th.font(10)).foregroundColor(th.dim)
            QuitButton()
        }.frame(height: 20)
    }
}

struct DropScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    let targeted: Bool
    var body: some View {
        let th = themes.theme
        VStack(spacing: 12) {
            TitleBar(right: "theme: \(th.name) · ⌘T to change")
            ZStack {
                Rectangle().stroke(targeted ? th.accent : th.dimmer, style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                VStack(spacing: 12) {
                    Text(th.label("drop a film here")).font(th.font(22, .medium)).foregroundColor(th.accent)
                    Text("mp4 or mkv · everything stays on this Mac").font(th.font(12)).foregroundColor(th.dim)
                    OutlineButton(title: "open a file…") { model.openPanel() }
                }
            }
        }.padding(18)
    }
}

struct FormatScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore

    var body: some View {
        let th = themes.theme
        let p = model.probe
        VStack(spacing: 12) {
            TitleBar(right: "step 1 / 2 · choose output format")
            if let p = p {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(URL(fileURLWithPath: p.path).lastPathComponent).font(th.font(13)).foregroundColor(th.accent).lineLimit(1)
                        Text("\(Format.clock(p.durationSeconds)) · \(p.video.width)x\(p.video.height) · \(p.sizeBytes / 1_000_000) MB · \(p.audio.count) audio · \(p.subtitles.count) subtitles")
                            .font(th.font(11)).foregroundColor(th.dim)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        ForEach(p.audio, id: \.index) { a in chip("audio \(a.language ?? "?") \(a.channels)ch \(a.codec)") }
                        ForEach(p.subtitles, id: \.index) { s in chip("sub \(s.language ?? "?") \(s.codec)") }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .overlay(Rectangle().stroke(th.dimmer, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
            Text(th.label("pick one to open the console")).font(th.font(11)).foregroundColor(th.dim)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                pad(.h264, "mp4", "H.264", "Plays on everything.\nTarget under 2.5 GB.")
                pad(.h265, "mkv", "H.265 · 10-bit", "Good balance.\nTarget under 2 GB.")
                pad(.av1, "mkv", "AV1", "Needs recent players.\nTarget under 2 GB.")
            }
            HStack {
                OutlineButton(title: "back", color: th.dim) { model.reset() }
                Text("track picker: all tracks are kept in this version").font(th.font(10)).foregroundColor(th.dimmer)
                Spacer()
            }
        }.padding(.horizontal, 18).padding(.vertical, 14)
    }

    func chip(_ s: String) -> some View {
        let th = themes.theme
        return Text(s).font(th.font(10)).foregroundColor(th.text).padding(.horizontal, 6).padding(.vertical, 3)
            .overlay(Rectangle().stroke(th.dimmer, lineWidth: 1))
    }

    func pad(_ f: OutputFormat, _ big: String, _ codec: String, _ note: String) -> some View {
        let th = themes.theme
        return Button { model.choose(f) } label: {
            VStack(alignment: .leading) {
                Text(th.label(big)).font(th.font(30, .bold))
                Spacer()
                Text(codec).font(th.font(16)).foregroundColor(th.accent)
                Text(note).font(th.font(12)).foregroundColor(th.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay(Rectangle().stroke(th.dimmer, lineWidth: 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).focusEffectDisabled()
    }
}

struct FailedScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    let message: String
    var body: some View {
        let th = themes.theme
        VStack(alignment: .leading, spacing: 12) {
            TitleBar()
            Text(th.label("something went wrong")).font(th.font(16, .medium)).foregroundColor(th.warn)
            ThemedScrollView { Text(message).font(th.font(11)).foregroundColor(th.text).textSelection(.enabled) }
            OutlineButton(title: "back") { model.reset() }
        }.padding(18)
    }
}
