import Contacts
import MapKit
import SwiftUI

struct Home: Codable, Equatable {
    let address: String
    let latitude: Double
    let longitude: Double
}

/// Asks for a home address, or reads it from the contact card. The address stays on this Mac, apart from looking it up
/// in Apple Maps. Nothing shows this yet: it's saved for planning walks. Reading the contact card also needs
/// ENABLE_RESOURCE_ACCESS_CONTACTS and INFOPLIST_KEY_NSContactsUsageDescription in Magrathea.xcconfig.
struct HomeRow: View {
    let atlas: Atlas
    @State private var home = UserDefaults.standard.data(forKey: "home").flatMap { try? JSONDecoder().decode(Home.self, from: $0) }
    @State private var editing = false
    @State private var address = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        Button {
            if let home = home {
                atlas.navigate(to: MKCoordinateRegion(center: .init(latitude: home.latitude, longitude: home.longitude),
                                                      latitudinalMeters: 1_800, longitudinalMeters: 1_800))
            } else { editing = true }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "house.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(Color.pink.gradient, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(home == nil ? "Add Home" : "Home").font(.body.weight(.medium))
                    Text(home?.address ?? "Plan walks from your door").font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if home != nil {
                Button("Change Address…") { address = home?.address ?? ""; editing = true }
                Button("Remove Home", role: .destructive) { home = nil }
            }
        }
        .onChange(of: home) { UserDefaults.standard.set(home.flatMap { try? JSONEncoder().encode($0) }, forKey: "home") }
        .popover(isPresented: $editing, arrowEdge: .trailing) { editor }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where’s home?").font(.headline)
            Text("Used to plan walks nearby.").font(.callout).foregroundStyle(.secondary)
            TextField("Street address, city", text: $address).textFieldStyle(.roundedBorder).onSubmit { save() }
            if let message { Text(message).font(.callout).foregroundStyle(.red) }
            HStack {
                Button("Use My Contact Card") { Task { await useContact() } }
                Spacer()
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .disabled(working)
        }
        .padding(18).frame(width: 330)
    }

    private func save() {
        Task {
            working = true
            defer { working = false }
            message = nil
            guard let request = MKGeocodingRequest(addressString: address),
                  let place = try? await request.mapItems.first else {
                message = "Couldn’t find that address."
                return
            }
            let point = place.location.coordinate
            home = Home(address: place.address?.shortAddress ?? address, latitude: point.latitude, longitude: point.longitude)
            editing = false
        }
    }

    private func useContact() async {
        working = true
        defer { working = false }
        message = nil
        let store = CNContactStore()
        guard (try? await store.requestAccess(for: .contacts)) == true else {
            message = "Allow Contacts in Privacy & Security settings, or type your address."
            return
        }
        let card = await Task.detached {
            try? CNContactStore().unifiedMeContactWithKeys(toFetch: [CNContactPostalAddressesKey as CNKeyDescriptor])
        }.value
        guard let addresses = card?.postalAddresses, let entry = addresses.first(where: { $0.label == CNLabelHome }) ?? addresses.first else {
            message = "Your contact card has no address."
            return
        }
        address = CNPostalAddressFormatter.string(from: entry.value, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", ")
    }
}
