
import SwiftUI

@main
struct VeloraApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VStack(spacing: 24) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 85))
                    .foregroundStyle(.mint)

                Text("VELORA")
                    .font(.system(size: 40, weight: .light))
                    .tracking(10)
                    .foregroundStyle(.white)

                Text("Every frame. A masterpiece.")
                    .font(.system(size: 14))
                    .foregroundStyle(.gray)

                Text("NATIVE • 0.1")
                    .font(.system(size: 12))
                    .tracking(4)
                    .foregroundStyle(.mint)
            }
        }
        .preferredColorScheme(.dark)
    }
}
