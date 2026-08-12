import SwiftUI

struct ContentView: View {
    @StateObject private var health = HealthKitManager()
    @State private var authError: String?
    @State private var authorized = false

    var body: some View {
        VStack(spacing: 24) {
            Text("Amazfit Health Sync")
                .font(.title2)
                .bold()

            Text("Pulls HRV + estimated body temperature from your Helio strap (via the homelab bridge) and logs them into Apple Health. Tap Sync whenever you want a fresh reading -- there's no background automation on the free-account path, so this is a manual button, not a silent daily job.")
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
            .disabled(health.isSyncing)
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

            Spacer()
        }
        .padding(.top, 60)
        .onAppear {
            health.requestAuthorization { success, error in
                authorized = success
                authError = success ? nil : (error ?? "Health access was not granted.")
            }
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
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
