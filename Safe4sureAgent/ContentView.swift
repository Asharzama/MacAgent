import SwiftUI

struct ContentView: View {
    @State private var usageDisplay: [AppUsageData] = []
    @State private var refreshTimer: Timer?

    var body: some View {
        VStack(spacing: 16) {
            Text("Safe4Sure Agent")
                .font(.title)
            Text("Running")
                .foregroundColor(.green)

            Divider()

            Text("App Usage (live)")
                .font(.headline)

            List {
                ForEach(usageDisplay.sorted(by: { $0.seconds > $1.seconds }), id: \.bundleId) { entry in
                    HStack {
                        Text(entry.appName)
                            .font(.system(size: 12))
                        Spacer()
                        Text(formatDuration(entry.seconds))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .frame(minHeight: 200)
        }
        .padding()
        .frame(width: 420, height: 500)
        .onAppear {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { _ in
                usageDisplay = AppUsageTracker.shared.currentSnapshot()
            }
        }
        .onDisappear {
            refreshTimer?.invalidate()
        }
    }

    func formatDuration(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

#Preview {
    ContentView()
}
