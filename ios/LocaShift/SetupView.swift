import SwiftUI
import UniformTypeIdentifiers

/// One-time setup: pairing file, WireGuard tunnel, connection test.
struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasPairing = PairingStore.exists
    @State private var importing = false
    @EnvironmentObject private var engine: SpoofEngine
    @State private var fileError: String?
    @State private var confirmRemoval = false
    @AppStorage("deviceIP") private var deviceIP = "10.7.0.1"
    @AppStorage("pairingPort") private var pairingPort = 0
    @State private var configURL: URL? = try? Loopback.writeConfigFile()

    private var pairingTypes: [UTType] {
        var t: [UTType] = [.propertyList, .xml, .data]
        if let m = UTType(filenameExtension: "mobiledevicepairing") { t.insert(m, at: 0) }
        if let r = UTType(filenameExtension: "rppairing") { t.insert(r, at: 0) }
        return t
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("1. Pairing file") {
                    HStack {
                        Image(systemName: hasPairing ? "checkmark.circle.fill" : "xmark.circle")
                            .foregroundStyle(hasPairing ? .green : .red)
                        Text(hasPairing ? "Pairing file imported" : "No pairing file yet")
                    }
                    Button(hasPairing ? "Replace pairing file" : "Import pairing file") { importing = true }
                    if hasPairing {
                        Button("Remove pairing file", role: .destructive) {
                            confirmRemoval = true
                        }
                    }
                    if let fileError { Text(fileError).foregroundStyle(.red) }
                    Text("Make it on your Mac with iLoader (Manage Pairing Files), then AirDrop it to this iPhone or save it in Files. You can also drop it into LocaShift's folder with Finder (iPhone → Files → LocaShift), named pairingFile.plist.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .disabled(!engine.canConfigure)

                Section("2. WireGuard tunnel") {
                    TimelineView(.periodic(from: .now, by: 2)) { _ in
                        let wireGuardSeen = Loopback.wireGuardSeen
                        Label(wireGuardSeen ? "Recent tunnel traffic" : "No recent tunnel traffic",
                              systemImage: wireGuardSeen ? "waveform" : "circle.dashed")
                            .foregroundStyle(.secondary)
                    }
                    if let configURL {
                        ShareLink(item: configURL) {
                            Label("Add LocaShift tunnel to WireGuard", systemImage: "square.and.arrow.up")
                        }
                    }
                    Text("If the LocaShift tunnel is already in WireGuard, keep it and turn it on. For first setup, share the file above with WireGuard. Leave the tunnel on during trips.")
                        .font(.footnote).foregroundStyle(.secondary)
                    DisclosureGroup("Connect automatically with Shortcuts") {
                        Text("In Shortcuts, open Automation and choose App. Select LocaShift, Is Opened and Run Immediately. Add Set VPN, choose Connect and select the LocaShift tunnel. This can switch off another VPN. Leave the tunnel on when switching apps during a trip.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("3. Developer Mode") {
                    Text("Settings → Privacy & Security → Developer Mode → ON (the iPhone restarts).")
                        .font(.footnote)
                }

                Section("4. Connection") {
                    HStack {
                        if engine.busy { ProgressView() }
                        Text(engine.detail)
                            .foregroundStyle(engine.lastError == nil ? Color.primary : Color.red)
                    }
                    if engine.lastError != nil {
                        Button(engine.clearPending ? "Retry STOP" : "Repair Connection") { engine.repair() }
                            .disabled(engine.busy || !hasPairing)
                        Text("Retries the connection without deleting your pairing file or saved places.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if !engine.isActive {
                        Button("Test connection") { engine.checkConnection() }
                            .disabled(engine.busy || !hasPairing)
                    }
                    if engine.isActive {
                        Text("Stop the simulation to edit pairing or advanced settings.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("Advanced") {
                    LabeledContent("iPhone address") {
                        TextField("10.7.0.1", text: $deviceIP)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                    }
                    LabeledContent("Pairing port (0 = auto)") {
                        TextField("0", value: $pairingPort, format: .number.grouping(.never))
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                }
                .disabled(!engine.canConfigure)
                .onChange(of: deviceIP) { _, _ in engine.settingsChanged() }
                .onChange(of: pairingPort) { _, _ in engine.settingsChanged() }

                Section {
                    Text("LocaShift keeps itself running in the background while faking, so leave it open in the app switcher. Pressing STOP returns the iPhone to its real GPS.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { hasPairing = PairingStore.exists }
            }
            .navigationTitle("Setup")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Remove this iPhone’s pairing file?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                Button("Remove pairing file", role: .destructive) {
                    guard engine.canConfigure else { return }
                    do {
                        try PairingStore.remove()
                        hasPairing = false
                        fileError = nil
                        engine.settingsChanged()
                    } catch { fileError = error.localizedDescription }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: pairingTypes) { result in
                guard engine.canConfigure else {
                    fileError = "Please wait for the connection check to finish, then import again."
                    return
                }
                do {
                    try PairingStore.importFile(from: result.get())
                    hasPairing = true
                    fileError = nil
                    engine.settingsChanged()
                    engine.checkConnection()
                } catch {
                    fileError = error.localizedDescription
                }
            }
        }
    }
}
