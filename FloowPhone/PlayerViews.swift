import AVKit
import FloowKit
import SwiftUI

/// The player: a dark room so the class is all there is. AirPlay is in the player's own controls.
struct PlayerRoom: View {
    let model: PlayerModel
    let canCast: Bool
    /// The class page's own Play on TV, with its Choose a TV sheet
    let playOnTv: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                RoomButton(symbol: "xmark", label: "Close the class") { model.close() }
                Text(model.title)
                    .font(Typeface.card)
                    .foregroundStyle(Palette.onDark)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                if canCast {
                    RoomButton(symbol: "tv", label: "Play on TV", action: playOnTv)
                        .disabled(model.busy)
                } else {
                    Color.clear.frame(width: 48, height: 48)
                }
            }
            .padding(.horizontal, 8)
            // A class on a Chromecast shows its remote on the class page instead
            Video(controller: model.video)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let line = model.error {
                Text(line)
                    .font(Typeface.small)
                    .foregroundStyle(Palette.onDark)
                    .multilineTextAlignment(.center)
                    .padding(16)
            }
        }
        .background(Palette.dark.ignoresSafeArea())
        .statusBarHidden()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player-room")
    }
}

private struct RoomButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var glyph: CGFloat = 20

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: glyph))
                .foregroundStyle(Palette.onDark)
                .frame(minWidth: 48, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct Video: UIViewControllerRepresentable {
    let controller: AVPlayerViewController

    func makeUIViewController(context: Context) -> AVPlayerViewController { controller }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}

/// The class page while its class plays on a Chromecast: the TV's controls, its volume, and Stop.
struct TvRemote: View {
    let tv: CastSession
    /// The class's length, for the progress bar
    let lengthMs: Int?
    let stop: () -> Void
    @State private var level = 1.0
    @State private var dragging = false

    var body: some View {
        VStack(spacing: 24) {
            Text("Playing on \(tv.tvName ?? "your TV")")
                .bodyText()
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 32) {
                RemoteButton(symbol: "gobackward.15", label: "Back 15 seconds", size: 48) { tv.skip(-15_000) }
                RemoteButton(symbol: tv.playing ? "pause.fill" : "play.fill", label: tv.playing ? "Pause" : "Play",
                             size: 72, filled: true) { tv.togglePlay() }
                RemoteButton(symbol: "goforward.15", label: "Forward 15 seconds", size: 48) { tv.skip(15_000) }
            }
            if let lengthMs, lengthMs > 0 {
                // Read each second: the TV sends no update while the class simply plays on
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    ProgressView(value: Double(min(tv.estimate, lengthMs)), total: Double(lengthMs))
                        .tint(Palette.ink)
                        .accessibilityLabel("Where the class is")
                        .accessibilityIdentifier("Where the class is")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("TV volume").fieldLabel().accessibilityHidden(true)
                // One volume command when a drag ends; VoiceOver's steps each send one
                Slider(value: $level, in: 0...1) { editing in
                    dragging = editing
                    if !editing { setVolume() }
                }
                .tint(Palette.ink)
                .accessibilityLabel("TV volume")
            }
            .onAppear { level = Double(tv.volume) }
            .onChange(of: level) {
                if !dragging { setVolume() }
            }
            Button(action: stop) {
                Text("Stop playing on TV").frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private func setVolume() {
        if Float(level) != tv.volume { tv.setVolume(Float(level)) }
    }
}

private struct RemoteButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    var filled = false
    let action: () -> Void
    /// The symbol's share of the button grows with text size from 0.4, up to 0.8 so it stays inside the circle
    @ScaledMetric(relativeTo: .body) private var share: CGFloat = 0.4

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * min(share, 0.8)))
                .foregroundStyle(filled ? Palette.ground : Palette.ink)
                .frame(width: size, height: size)
                .background(filled ? Palette.ink : Color.clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Above the tab bar on every screen while a class plays on a Chromecast: which class on which TV, and pause. It
/// opens the class page with the remote.
struct CastBar: View {
    let tv: CastSession
    let open: (String) -> Void

    var body: some View {
        if let id = tv.classId, tv.covering.isEmpty {
            HStack(spacing: 8) {
                Button { open(id) } label: {
                    Text("\(tv.title) on \(tv.tvName ?? "your TV")")
                        .font(Typeface.control)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                RemoteButton(symbol: tv.playing ? "pause.fill" : "play.fill", label: tv.playing ? "Pause" : "Play",
                             size: 48) { tv.togglePlay() }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 64)
            // Only the bar itself: a colour would otherwise run on under the tab bar
            .background(Palette.tint, ignoresSafeAreaEdges: [])
            .overlay(alignment: .top) { Hairline() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("cast-bar")
        }
    }
}

/// Play on TV: the TVs this phone can play to, a 56pt row each.
struct ChooseTv: View {
    let rows: [CastSession.Row]
    let pick: (CastSession.Row) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choose a TV")
                .sectionTitle()
                .padding(.bottom, 16)
            ForEach(rows, id: \.self) { row in
                switch row {
                case .airPlay:
                    AirPlayRow { pick(row) }
                case .chromecast:
                    TvRow(symbol: "tv", name: "Chromecast") { pick(row) }
                case .playOn(let name):
                    TvRow(symbol: "tv", name: "Play on \(name)") { pick(row) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.ground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}

private struct TvRow: View {
    let symbol: String
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(Typeface.body)
                    .foregroundStyle(Palette.ink)
                    .accessibilityHidden(true)
                Text(name).bodyText()
                Spacer(minLength: 0)
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// Apple's own AirPlay button covers the row, so a tap anywhere opens Apple's picker.
private struct AirPlayRow: View {
    let ended: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "airplayvideo")
                .font(Typeface.body)
                .foregroundStyle(Palette.ink)
            Text("Apple TV (AirPlay)").bodyText()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 56)
        .overlay { RoutePicker(ended: ended) }
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Apple TV (AirPlay)")
        .accessibilityAddTraits(.isButton)
    }
}

private struct RoutePicker: UIViewRepresentable {
    let ended: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(ended: ended)
    }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        context.coordinator.ended = ended
    }

    // The picker closes the same way whether a TV was chosen or not: the AirPlay check after it decides
    @MainActor final class Coordinator: NSObject, @preconcurrency AVRoutePickerViewDelegate {
        var ended: () -> Void

        init(ended: @escaping () -> Void) {
            self.ended = ended
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            ended()
        }
    }
}

/// Then a quiet screen: thanks, the next class shown small, and Done. Nothing plays on.
struct EndScreen: View {
    let next: ClassSummary?
    let done: () -> Void

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 40) {
                    Wordmark()
                    Text("Thank you for practising today.")
                        .font(Typeface.page)
                        .foregroundStyle(Palette.ink)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    if let next {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Next time").labelText()
                            HStack(spacing: 16) {
                                Thumb(url: next.thumbURL).frame(width: 96)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(next.title).cardName().lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(Format.meta(next)).smallText()
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .frame(maxWidth: 360)
                    }
                    Button("Done for today", action: done)
                        .buttonStyle(.primary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 48)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
        .background(Palette.ground.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("end-screen")
    }
}
