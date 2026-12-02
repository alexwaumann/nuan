import SwiftUI
import TranslateCore
import TranslatePipeline
import TranslateStore
import TranslateUI

/// The People tab: everyone, add and edit in a sheet, history per person.
struct PeopleView: View {
    @Environment(AppModel.self) private var app
    @State private var editing: EditTarget?

    enum EditTarget: Identifiable {
        case new
        case existing(Contact)
        var id: String {
            switch self {
            case .new: "new"
            case .existing(let c): c.id
            }
        }
    }

    private var sorted: [Contact] {
        app.contacts.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            ForEach(sorted) { c in
                Button {
                    editing = .existing(c)
                } label: {
                    ContactRow(contact: c)
                }
                .foregroundStyle(.primary)
                .accessibilityLabel("Edit \(c.name)")
                .accessibilityIdentifier("people.row")
                .swipeActions(edge: .trailing) {
                    Button("History", systemImage: "clock.arrow.circlepath") { app.showHistory(contactId: c.id) }
                        .tint(.accentColor)
                    Button("Talk", systemImage: "person.2.wave.2") { app.talkInPerson(contactId: c.id) }
                        .tint(.indigo)
                }
                .contextMenu {
                    Button("Talk in person with \(c.name)", systemImage: "person.2.wave.2") { app.talkInPerson(contactId: c.id) }
                    Button("History with \(c.name)", systemImage: "clock.arrow.circlepath") { app.showHistory(contactId: c.id) }
                    Button("Edit", systemImage: "pencil") { editing = .existing(c) }
                }
            }
        }
        .overlay {
            if app.contacts.isEmpty {
                ContentUnavailableView {
                    Label("No one here yet", systemImage: "person.2")
                } description: {
                    Text("Add the people you talk with so replies use the right formality and pronouns for each of them.")
                } actions: {
                    Button("Add someone") { editing = .new }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("people.addEmpty")
                }
            }
        }
        .navigationTitle("People")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add", systemImage: "plus") { editing = .new }
                    .accessibilityIdentifier("people.add")
            }
        }
        .sheet(item: $editing) { target in
            switch target {
            case .new:
                ContactEditor(contact: nil, initial: blank)
            case .existing(let c):
                ContactEditor(contact: c, initial: c.input)
            }
        }
    }

    /// A new person starts from the settings.
    private var blank: ContactInput {
        ContactInput(
            name: "", lang: app.settings.otherLang, gender: .neutral, relativeAge: .unknown, relationship: "", origin: "",
            defaultRegister: app.settings.defaultRegister, defaultWantAudio: app.settings.defaultWantAudio, notes: "")
    }
}

struct ContactRow: View {
    let contact: Contact

    var body: some View {
        HStack(spacing: 12) {
            Text(String(contact.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased().ifEmpty("?"))
                .font(.headline)
                .foregroundStyle(.tint)
                .frame(width: 40, height: 40)
                .background(.tint.opacity(0.14), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.name).font(.body.weight(.medium))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
    }

    private var detail: String {
        [contact.relationship, contact.origin, Format.languageName(contact.lang), contact.defaultRegister.label]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

/// Add or edit a person, every field with its label and hint.
struct ContactEditor: View {
    let contact: Contact?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var c: ContactInput
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var busy = false

    init(contact: Contact?, initial: ContactInput) {
        self.contact = contact
        _c = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $c.name)
                        .textContentType(.name)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("contact.name")
                    LanguageMenu("Language", selection: $c.lang)
                    Picker("Gender", selection: $c.gender) {
                        ForEach([SpeakerGender.female, .male, .neutral], id: \.self) { g in
                            Text(g.contactLabel).tag(g)
                        }
                    }
                    Picker("Their age", selection: $c.relativeAge) {
                        ForEach(RelativeAge.allCases, id: \.self) { a in
                            Text(a.label).tag(a)
                        }
                    }
                    LabeledContent("Relationship") {
                        TextField("friend, girlfriend, coworker…", text: $c.relationship)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Relationship")
                            .accessibilityIdentifier("contact.relationship")
                    }
                }
                Section {
                    TextField("e.g. Pattaya, originally from Udon Thani", text: $c.origin)
                        .accessibilityLabel("From / lives in")
                        .accessibilityIdentifier("contact.origin")
                } header: {
                    Text("From / lives in")
                } footer: {
                    Text("Helps with regional wording and accent.")
                }
                Section {
                    RegisterMenu("Default formality", selection: $c.defaultRegister)
                        .accessibilityIdentifier("contact.register")
                } footer: {
                    Text(c.defaultRegister.hintSentence)
                }
                Section {
                    HintToggle(
                        "Generate audio", hint: "For replies to them, unless you change it for a message",
                        isOn: $c.defaultWantAudio)
                    .accessibilityIdentifier("contact.audio")
                }
                Section {
                    TextField("Nicknames, how you met, things to keep in mind…", text: $c.notes, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityLabel("Notes")
                        .accessibilityIdentifier("contact.notes")
                } header: {
                    Text("Notes")
                } footer: {
                    Text("Used as context when reading and writing their messages.")
                }
                if let error {
                    Section { ErrorBanner(error).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                if let contact {
                    Section {
                        Button("Talk in person", systemImage: "person.2.wave.2") {
                            dismiss()
                            app.talkInPerson(contactId: contact.id)
                        }
                        .disabled(busy || c != contact.input)
                        .accessibilityIdentifier("contact.live")
                    } footer: {
                        Text("Put the phone between you and take turns speaking. Earlier conversations are listed there too.")
                    }
                }
                if contact != nil {
                    Section {
                        Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                            .disabled(busy)
                            .accessibilityIdentifier("contact.delete")
                    }
                }
            }
            .navigationTitle(contact == nil ? "Add someone" : (contact?.name ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Saving…" : "Save", role: .confirm) { save() }
                        .disabled(busy)
                        .accessibilityIdentifier("contact.save")
                }
            }
            .confirmationDialog(
                "Delete \(contact?.name ?? "")? Messages stay in history.", isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { remove() }
                Button("Keep", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(busy || c != (contact?.input ?? c))
    }

    private func save() {
        guard let env = app.env else { return }
        guard !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = "Give them a name."
            return
        }
        var input = c
        input.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        input.relationship = c.relationship.trimmingCharacters(in: .whitespacesAndNewlines)
        input.origin = c.origin.trimmingCharacters(in: .whitespacesAndNewlines)
        input.notes = c.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        error = nil
        do {
            if let contact {
                try env.database.contacts.update(contact.id, input)
            } else {
                try env.database.contacts.create(input)
            }
            dismiss()
        } catch {
            self.error = userMessage(error)
        }
        busy = false
    }

    private func remove() {
        guard let env = app.env, let contact else { return }
        busy = true
        do {
            try env.database.contacts.delete(contact.id)
            if app.historyFilter == contact.id { app.historyFilter = nil }
            dismiss()
        } catch {
            self.error = userMessage(error)
        }
        busy = false
    }
}
