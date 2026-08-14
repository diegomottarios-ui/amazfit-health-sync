import SwiftUI

struct ContentView: View {
    @StateObject private var health = HealthKitManager()
    @State private var authError: String?
    @State private var authorized = false
    @State private var showBackfillConfirm = false

    var body: some View {
        VStack(spacing: 20) {
            Text("Amazfit Health Sync")
                .font(.title2)
                .bold()

            Text("Pulls HRV + estimated body temperature from your Helio strap (via the homelab bridge) and logs them into Apple Health. Tap Sync whenever you want fresh readings -- there's no background automation on the free-account path, so this is a manual button, not a silent daily job.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button(action: syncTapped) {
                if health.isSyncing {
                    ProgressView()
                } else {
                    Text("Sync Now")
                        .bold()
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(health.isSyncing || health.isBackfilling)
            .padding(.horizontal)

            Text(health.statusText)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            if let authError {
                Text(authError)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(.horizontal)
            }

            Divider().padding(.vertical, 4)

            VStack(spacing: 10) {
                Text("One-time import of older readings that were never synced to Apple Health -- safe to run more than once, already-imported readings are skipped automatically.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                Button(action: { showBackfillConfirm = true }) {
                    if health.isBackfilling {
                        ProgressView()
                    } else {
                        Text("Import History (1 year)")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(health.isSyncing || health.isBackfilling)
                .padding(.horizontal)

                if !health.backfillStatusText.isEmpty {
                    Text(health.backfillStatusText)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
            }

            Spacer()
        }
        .padding(.top, 50)
        .onAppear {
            health.requestAuthorization { success, error in
                authorized = success
                authError = success ? nil : (error ?? "Health access was not granted.")
            }
        }
        .alert("Import a year of history?", isPresented: $showBackfillConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Import") { runBackfill() }
        } message: {
            Text("This fetches up to 365 days of past HRV and temperature readings from the bridge and writes any that aren't already in Apple Health. It can take up to a minute or two.")
        }
    }

    private func syncTapped() {
        if authorized {
            health.sync()
        } else {
            health.requestAuthorization { success, error in
                authorized = success
                if success {
                    health.sync()
                } else {
                    authError = error ?? "Health access was not granted."
                }
            }
        }
    }

    private func runBackfill() {
        if authorized {
            health.backfill(days: 365)
        } else {
            health.requestAuthorization { success, error in
                authorized = success
                if success {
                    health.backfill(days: 365)
                } else {
                    authError = error ?? "Health access was not granted."
                }
            }
        }
    }
}

// Using the pre-#Preview-macro syntax deliberately -- #Preview requires
// Swift 5.9 / Xcode 15+, and this project targets Xcode 14.2.1 (the last
// version that runs on macOS 12), which only has PreviewProvider.
struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
