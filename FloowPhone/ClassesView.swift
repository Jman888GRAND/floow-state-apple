import FloowKit
import Observation
import SwiftUI

@MainActor @Observable
final class ClassesModel {
    var classes: [ClassSummary] = []
    var loaded = false
    var failed: String?

    func load(_ session: Session) async {
        do {
            classes = try await session.api.classes().classes.sorted { $0.publishedAt > $1.publishedAt }
            failed = nil
        } catch {
            failed = session.line(for: error, otherwise: "Classes could not load. Check your connection and pull down to try again.")
        }
        loaded = true
    }
}

struct ClassesView: View {
    @Environment(Session.self) private var session
    @State private var model = ClassesModel()
    @State private var filters = Filters()
    @State private var open: FilterGroup?

    private var classes: [ClassSummary] { model.classes }
    private var shown: [ClassSummary] { classes.filter(filters.matches) }
    private var tags: [Filters.Tag] { filters.tags(in: classes) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    Text("Classes").pageTitle()
                    Spacer(minLength: 0)
                    if !tags.isEmpty {
                        Button("Clear all") { filters.picked = [:] }
                            .buttonStyle(.textLink)
                    }
                }
                .frame(minHeight: 48)
                .padding(.top, 24)
                .padding(.bottom, 16)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(FilterGroup.allCases) { group in
                        FilterButton(group: group, count: filters.picked[group]?.count ?? 0) { open = group }
                    }
                }

                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(tags, id: \.self) { tag in
                                Button { filters.toggle(tag.group, tag.value) } label: {
                                    HStack(spacing: 8) {
                                        Text(tag.value)
                                        Image(systemName: "xmark").accessibilityHidden(true)
                                    }
                                    .font(Typeface.small)
                                    .foregroundStyle(Palette.ink)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 40)
                                    .background(Palette.tint)
                                    .overlay(Rectangle().stroke(Palette.ink, lineWidth: 1))
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(tag.value)")
                            }
                        }
                        .padding(1)
                    }
                    .padding(.top, 16)
                }

                VStack(alignment: .leading, spacing: 0) {
                    if let failed = model.failed {
                        Text(failed).bodyText()
                    } else if model.loaded && shown.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(classes.isEmpty ? "No classes yet." : "No classes match these filters").cardName()
                            if !classes.isEmpty {
                                Button("Clear all") { filters.picked = [:] }
                                    .buttonStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 32)
                    } else {
                        ForEach(shown, id: \.id) { item in
                            NavigationLink(value: ClassRoute(id: item.id)) { ClassCard(item: item) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("class.\(item.id)")
                        }
                    }
                }
                .padding(.top, 32)
            }
            .padding(.horizontal, 16)
        }
        .screen("Classes")
        .refreshable { await model.load(session) }
        .sheet(item: $open) { group in
            FilterSheet(group: group, options: group.options(in: classes), filters: $filters)
        }
        .task { await model.load(session) }
    }
}

private struct FilterButton: View {
    let group: FilterGroup
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(group.name).font(Typeface.control)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 13)).accessibilityHidden(true)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(count > 0 ? Palette.tint : Color.clear)
            .overlay(Rectangle().stroke(count > 0 ? Palette.ink : Palette.lineStrong, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group.name)
        .accessibilityValue(selected)
    }

    private var selected: String {
        count > 0 ? "\(count) selected" : ""
    }
}

/// A filter's options, as a sheet from the bottom like the website's phone layout.
private struct FilterSheet: View {
    let group: FilterGroup
    let options: [String]
    @Binding var filters: Filters
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(group.name).sectionTitle()
                VStack(spacing: 0) {
                    ForEach(options, id: \.self) { option in
                        let on = filters.picked[group]?.contains(option) == true
                        Button { filters.toggle(group, option) } label: {
                            HStack(spacing: 16) {
                                Checkbox(on: on)
                                Text(option).font(Typeface.control).foregroundStyle(Palette.ink)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .overlay(alignment: .top) { Hairline() }
                    }
                }
                .overlay(alignment: .bottom) { Hairline() }
                HStack {
                    Button("Clear all") { filters.picked = [:] }
                        .buttonStyle(.textLink)
                    Spacer(minLength: 16)
                    Button("Show classes") { dismiss() }
                        .buttonStyle(.primary)
                }
            }
            .padding(24)
        }
        .background(Palette.ground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}

private struct Checkbox: View {
    let on: Bool

    var body: some View {
        ZStack {
            Rectangle().fill(on ? Palette.ink : Palette.field)
            Rectangle().stroke(Palette.ink, lineWidth: 1)
            if on {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ground)
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

private struct ClassCard: View {
    let item: ClassSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Thumb().padding(.bottom, 8)
            Text(item.title).cardName().lineLimit(2)
            Text(Format.meta(item)).smallText()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 32)
        .contentShape(Rectangle())
    }
}
