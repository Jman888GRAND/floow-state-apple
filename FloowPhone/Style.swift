import CoreText
import SwiftUI

// The member website's look: Ink and brass, square corners, an 8pt spacing scale.

enum Palette {
    static var ground: Color { Color(hex: 0xF6F3EC) }
    static var ink: Color { Color(hex: 0x1F1715) }
    static var inkPress: Color { .black }
    static var soft: Color { Color(hex: 0x5A4F48) }
    static var brass: Color { Color(hex: 0x7A6633) }
    static var tint: Color { Color(hex: 0xECE6DA) }
    static var tintPress: Color { Color(hex: 0xE2DACB) }
    static var field: Color { Color(hex: 0xFBF9F4) }
    static var line: Color { Color(hex: 0x1F1715, opacity: 0.14) }
    static var lineStrong: Color { Color(hex: 0x1F1715, opacity: 0.32) }
    /// A text box's edge: 3.82:1 on the ground, so the box can be seen
    static var fieldEdge: Color { Color(hex: 0x1F1715, opacity: 0.55) }
    static var shade: Color { Color(hex: 0xDCD5C8) }
    /// The player room and the TV
    static var dark: Color { Color(hex: 0x1F1715) }
    static var onDark: Color { Color(hex: 0xF3EDE2) }
    /// Only on dark, under ink text
    static var gold: Color { Color(hex: 0xA08A55) }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// IM Fell English italic for the wordmark only, Alegreya for headings and Florence's voice lines, Arial for the rest.
/// Each size scales with Dynamic Type.
enum Typeface {
    static func register() {
        for url in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    static var wordmark: Font { .custom("IM_FELL_English_Italic", size: 22, relativeTo: .title3) }
    static var page: Font { .custom("Alegreya-Regular", size: 32, relativeTo: .largeTitle) }
    static var section: Font { .custom("Alegreya-Regular", size: 24, relativeTo: .title2) }
    static var card: Font { .custom("Alegreya-Regular", size: 18, relativeTo: .headline) }
    static var voice: Font { .custom("Alegreya-Italic", size: 18, relativeTo: .body) }
    static var body: Font { .custom("ArialMT", size: 16, relativeTo: .body) }
    static var control: Font { .custom("ArialMT", size: 15, relativeTo: .callout) }
    static var small: Font { .custom("ArialMT", size: 14, relativeTo: .subheadline) }
    static var label: Font { .custom("ArialMT", size: 13, relativeTo: .footnote) }
}

extension View {
    func pageTitle() -> some View {
        font(Typeface.page).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
    }

    func sectionTitle() -> some View {
        font(Typeface.section).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
    }

    func cardName() -> some View {
        font(Typeface.card).foregroundStyle(Palette.ink)
    }

    func voiceText() -> some View {
        font(Typeface.voice).foregroundStyle(Palette.ink)
    }

    func bodyText() -> some View {
        font(Typeface.body).foregroundStyle(Palette.ink)
    }

    func smallText() -> some View {
        font(Typeface.small).foregroundStyle(Palette.soft)
    }

    func labelText() -> some View {
        font(Typeface.label).tracking(0.26).foregroundStyle(Palette.soft)
    }

    func fieldLabel() -> some View {
        font(Typeface.control).foregroundStyle(Palette.ink)
    }

    func field() -> some View {
        font(Typeface.body)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .background(Palette.field)
            .overlay(Rectangle().stroke(Palette.fieldEdge, lineWidth: 1))
    }

    /// A signed-in screen: the ground colour, the wordmark at the top, and the screen's name for VoiceOver.
    func screen(_ title: String) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.ground.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Wordmark() }
            }
            .toolbarBackground(Palette.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

struct Wordmark: View {
    var body: some View {
        Text("floow state")
            .font(Typeface.wordmark)
            .tracking(2.4)
            .foregroundStyle(Palette.ink)
    }
}

/// A class's picture at 16:9, filling the frame and cropped to it. The grey block shows while it loads, and stays when
/// there is no picture or it cannot load.
struct Thumb: View {
    let url: URL?

    var body: some View {
        Palette.shade
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                AsyncImage(url: nil) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.clear
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// Says a line to VoiceOver. The tests swap it for a spy.
@MainActor var announcer: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

/// VoiceOver reads an error or confirmation once, when it appears.
@MainActor func announce(_ line: String) {
    announcer(line)
}

/// Puts up an error or confirmation line, announced unless the same line is already up.
@MainActor func show(_ line: String?, in shown: inout String?) {
    if let line, line != shown { announce(line) }
    shown = line
}

/// A page while it loads: tint blocks in the page's own layout. VoiceOver hears "Loading".
struct Loading<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
            .accessibilityIdentifier("loading")
    }
}

/// One placeholder block: a line of text, a button or a picture.
struct Bone: View {
    var width: CGFloat?
    var height: CGFloat = 16
    var picture = false

    var body: some View {
        if picture {
            Palette.tint.aspectRatio(16.0 / 9.0, contentMode: .fit)
        } else {
            Palette.tint.frame(width: width, height: height)
        }
    }
}

/// Something that failed: the line in a tinted box with a brass left edge, and Try again inside when it can be retried.
struct ErrorBox: View {
    let line: String
    var retry: (@MainActor () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(line)
                .bodyText()
                .fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button("Try again") { retry() }
                    .buttonStyle(.primary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.tint)
        .overlay(alignment: .leading) { Palette.brass.frame(width: 2) }
    }
}

struct Hairline: View {
    var body: some View {
        Palette.line.frame(height: 1)
    }
}

/// A section of a page: a hairline above, then its content.
struct Block<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)
            .overlay(alignment: .top) { Hairline() }
    }
}

// MARK: Buttons: primary, secondary, text link. Nothing else presses.

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration)
    }

    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(Typeface.control)
                .tracking(0.3)
                .foregroundStyle(Palette.ground)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .frame(minHeight: 48)
                .background(configuration.isPressed ? Palette.inkPress : Palette.ink)
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.4)
        }
    }
}

struct SecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration)
    }

    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(Typeface.control)
                .tracking(0.3)
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .frame(minHeight: 48)
                .background(configuration.isPressed ? Palette.tintPress : Color.clear)
                .overlay(Rectangle().stroke(Palette.ink, lineWidth: 1))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.4)
        }
    }
}

/// No side padding so it lines up with text, still 48pt high to tap.
struct TextLink: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typeface.control)
            .underline()
            .foregroundStyle(configuration.isPressed ? Palette.ink : Palette.brass)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == PrimaryButton {
    static var primary: PrimaryButton { PrimaryButton() }
}

extension ButtonStyle where Self == SecondaryButton {
    static var secondary: SecondaryButton { SecondaryButton() }
}

extension ButtonStyle where Self == TextLink {
    static var textLink: TextLink { TextLink() }
}
