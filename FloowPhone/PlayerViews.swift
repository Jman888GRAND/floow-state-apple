import AVKit
import FloowKit
import SwiftUI

/// The player: a dark room so the class is all there is. AirPlay is in the player's own controls.
struct PlayerRoom: View {
    let model: PlayerModel
    let canCast: Bool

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
                if canCast && model.watching != .tv {
                    RoomButton(symbol: "tv", label: "Play on TV") { model.playOnTv() }
                        .disabled(model.busy)
                } else {
                    Color.clear.frame(width: 48, height: 48)
                }
            }
            .padding(.horizontal, 8)
            ZStack {
                if model.watching == .tv {
                    VStack(spacing: 24) {
                        Text("Playing on \(model.tvName ?? "your TV")")
                            .font(Typeface.card)
                            .foregroundStyle(Palette.onDark)
                            .multilineTextAlignment(.center)
                        Button { model.stopTv() } label: {
                            Text("Stop playing on TV")
                                .font(Typeface.control)
                                .tracking(0.3)
                                .foregroundStyle(Palette.ink)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 8)
                                .frame(minHeight: 48)
                                .background(Palette.gold)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                } else {
                    Video(controller: model.video)
                }
            }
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

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(Palette.onDark)
                .frame(width: 48, height: 48)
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
                                Thumb().frame(width: 96)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(next.title).cardName().lineLimit(1)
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
