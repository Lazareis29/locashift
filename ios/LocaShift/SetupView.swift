import SwiftUI
import UniformTypeIdentifiers

/// One-time setup: pairing file, LocalDevVPN, connection test.
struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var hasPairing = PairingStore.exists
    @State private var importing = false
    @State private var testing = false
    @State private var testResult: String?
    @State private var testOK = false
    @AppStorage("deviceIP") private var deviceIP = "10.7.0.1"
    @AppStorage("pairingPort") private var pairingPort = 0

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
                            PairingStore.remove()
                            hasPairing = false
                        }
                    }
                    Text("Make it on your Mac with iLoader (Manage Pairing Files), then AirDrop it to this iPhone or save it in Files. You can also drop it into LocaShift's folder with Finder (iPhone → Files → LocaShift), named pairingFile.plist.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("2. LocalDevVPN") {
                    Text("Install LocalDevVPN from the App Store and turn it ON. It must stay on while LocaShift is faking your location.")
                        .font(.footnote)
                }

                Section("3. Developer Mode") {
                    Text("Settings → Privacy & Security → Developer Mode → ON (the iPhone restarts).")
                        .font(.footnote)
                }

                Section("4. Test") {
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Text("Test connection")
                            if testing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(testing || !hasPairing)
                    if let testResult {
                        Text(testResult)
                            .font(.footnote)
                            .foregroundStyle(testOK ? .green : .red)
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

                Section {
                    Text("LocaShift keeps itself running in the background while faking, so leave it open in the app switcher. Pressing STOP returns the iPhone to its real GPS.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Setup")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: pairingTypes) { result in
                switch result {
                case .success(let url):
                    do {
                        try PairingStore.importFile(from: url)
                        hasPairing = true
                        testResult = nil
                    } catch {
                        testOK = false
                        testResult = "Couldn't import that file: \(error.localizedDescription)"
                    }
                case .failure(let error):
                    testOK = false
                    testResult = error.localizedDescription
                }
            }
        }
    }

    private func runTest() {
        testing = true
        testResult = nil
        let settings = LinkSettings.load()
        DeviceLink.shared.queue.async {
            let message: String
            let ok: Bool
            do {
                try DeviceLink.shared.testConnection(settings: settings)
                ok = true
                message = "Connected! LocaShift can control this iPhone's location."
            } catch {
                ok = false
                message = error.localizedDescription
            }
            DispatchQueue.main.async {
                testing = false
                testOK = ok
                testResult = message
            }
        }
    }
}
