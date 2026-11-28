import SwiftUI

@main
struct HelpeApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "shippingbox")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.tint)

            Text("Helpe")
                .font(.title2.weight(.semibold))

            Text("Placeholder app for IPA packaging.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}
