import FloowKit
import Observation
import SwiftUI

@MainActor @Observable
final class AccountModel {
    var me: Me?
    var devices: [Device] = []
    var loadError: String?
    var devicesError: String?
    var signOutError: String?
    var busy = false

    var planLines: [String] {
        Format.membership(me?.subscription, now: Int(Date().timeIntervalSince1970 * 1000))
    }

    func load(_ session: Session) async {
        do {
            async let member = session.api.me()
            async let list = session.api.devices()
            let (loaded, signedIn) = try await (member, list)
            me = loaded
            devices = signedIn.devices
            loadError = nil
        } catch {
            loadError = session.line(for: error, otherwise: "Your account could not load. Check your connection and refresh the page.")
        }
    }

    func signOut(device: Device, _ session: Session) async {
        guard let me else { return }
        devicesError = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.stepUp.guarded(session, me: me) {
                try await session.api.signOutDevice(sessionId: device.id)
            }
        } catch {
            devicesError = session.line(for: error, Lines.account, otherwise: Lines.generic)
        }
        do {
            devices = try await session.api.devices().devices
        } catch {
            devicesError = session.line(for: error, Lines.account, otherwise: Lines.generic)
        }
    }

    /// Ends this device's session; the stored token goes with it.
    func signOut(_ session: Session) async {
        signOutError = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.signOut()
            session.signedOut()
        } catch {
            signOutError = session.line(for: error, Lines.account, otherwise: Lines.generic)
        }
    }
}

struct AccountView: View {
    @Environment(Session.self) private var session
    @State private var model = AccountModel()
    @State private var note = MessageModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Text("Account").pageTitle()
                if let line = model.loadError {
                    Text(line).bodyText()
                }
                if let me = model.me {
                    Block {
                        Text("Your plan").sectionTitle()
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(model.planLines.enumerated()), id: \.offset) { index, line in
                                Text(line).font(index == 0 ? Typeface.card : Typeface.body).foregroundStyle(Palette.ink)
                            }
                        }
                    }

                    Block {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Email").smallText()
                            Text(me.email ?? "No email yet").bodyText()
                        }
                        Button("Sign out") { Task { await model.signOut(session) } }
                            .buttonStyle(.textLink)
                            .disabled(model.busy)
                        if let line = model.signOutError {
                            Text(line).smallText()
                        }
                    }

                    Block {
                        Text("Devices").sectionTitle()
                        VStack(spacing: 0) {
                            ForEach(model.devices, id: \.id) { device in
                                DeviceRow(device: device) {
                                    Task { await model.signOut(device: device, session) }
                                }
                                .disabled(model.busy)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if !model.devices.isEmpty { Hairline() }
                        }
                        if let line = model.devicesError {
                            Text(line).smallText()
                        }
                    }

                    Block {
                        Text("Write to us").sectionTitle()
                        if note.sent {
                            Text("Thank you, we have your note").cardName()
                            Text("A person replies to \(me.email ?? "you") within one working day.").bodyText()
                            Button("Back to account") { note.sent = false }
                                .buttonStyle(.textLink)
                        } else {
                            MessageField(label: "Your note to us", model: note)
                            HStack(spacing: 16) {
                                Button("Send") { Task { await note.send(session, classId: nil, MessageModel.noteLines) } }
                                    .buttonStyle(.primary)
                                    .disabled(note.busy)
                                Text("A person replies within one working day.").smallText()
                            }
                            Text("About a class? Use \"Message Florence about this class\" on the class page.").smallText()
                        }
                    }

                    Block {
                        NavigationLink("Delete account") { DeleteAccountView(me: me) }
                            .buttonStyle(.textLink)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .screen("Account")
        .task { await model.load(session) }
    }
}

private struct DeviceRow: View {
    let device: Device
    let signOut: () -> Void

    private var name: String {
        if let label = device.label { return label }
        switch device.client {
        case .web: return "Web browser"
        case .tvWeb: return "TV"
        case .ios: return "iPhone"
        case .tvos: return "Apple TV"
        case .unknown: return "Device"
        }
    }

    private var seen: String {
        device.current ? "This device" : "Last used \(Format.date(device.lastSeenAt))"
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).bodyText()
                Text(seen).smallText()
            }
            Spacer(minLength: 0)
            if !device.current {
                Button("Sign out", action: signOut)
                    .buttonStyle(.textLink)
                    .accessibilityLabel("Sign out \(name)")
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .overlay(alignment: .top) { Hairline() }
    }
}
