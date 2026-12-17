import SwiftUI

struct RadiosView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @State private var adding = false

    private let cols = [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("RADIOS").font(.system(size: 20, weight: .bold)).tracking(3)
                    Spacer()
                    LabeledKey(legend: "Ajouter une radio", width: 70, height: 46, action: { adding = true }) {
                        Image(systemName: "plus").font(.system(size: 15, weight: .bold))
                    }
                }
                LazyVGrid(columns: cols, spacing: 14) {
                    ForEach(library.radios) { r in
                        RadioCard(radio: r, active: player.now?.radioID == r.id)
                            .onTapGesture { player.play(radio: r) }
                            .contextMenu {
                                Button("Lire") { player.play(radio: r) }
                                Button("Copier l'URL du flux") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(r.url, forType: .string)
                                }
                                Divider()
                                Button("Supprimer", role: .destructive) { library.deleteRadio(r.id) }
                            }
                    }
                }
                Text("Astuce : colle l'URL directe du flux (.mp3, .aac, .m3u8, .pls). Clic droit sur une radio pour la supprimer.")
                    .font(.callout).foregroundStyle(Theme.muted)
            }
            .padding(24)
        }
        .sheet(isPresented: $adding) { AddRadioSheet() }
    }
}

struct RadioCard: View {
    let radio: Radio
    let active: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.06))
                    .overlay(Text(initials).font(.system(size: 20, weight: .bold)).foregroundStyle(active ? Theme.yellow : .secondary))
                Circle().fill(active ? Theme.red : Color(white: 0.2)).frame(width: 6, height: 6)
                    .shadow(color: active ? Theme.red : .clear, radius: 4).padding(8)
            }
            .frame(height: 70)
            Text(radio.name).fontWeight(.semibold).lineLimit(1)
            Text(radio.note.isEmpty ? (URL(string: radio.url)?.host ?? radio.url) : radio.note)
                .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(active ? Theme.selected : Theme.card))
        .contentShape(Rectangle())
    }
    private var initials: String {
        let words = radio.name.split(separator: " ")
        if words.count >= 2 { return words.prefix(3).compactMap { $0.first.map(String.init) }.joined().uppercased() }
        return String(radio.name.prefix(4)).uppercased()
    }
}

struct AddRadioSheet: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ajouter une radio").font(.title2.weight(.bold))
            TextField("Nom (ex. Rinse FM)", text: $name)
            TextField("URL du flux (https://...)", text: $url)
            TextField("Ville ou note (facultatif)", text: $note)
            HStack {
                Spacer()
                Button("Annuler") { dismiss() }
                Button("Ajouter") {
                    library.addRadio(name: name.isEmpty ? (URL(string: url)?.host ?? "Radio") : name, url: url, note: note)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(URL(string: url)?.scheme == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 440)
    }
}
