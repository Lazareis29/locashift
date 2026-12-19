import SwiftUI

/// Speed choices apply immediately to the simulation, including an existing route.
struct SpeedSheet: View {
    @EnvironmentObject private var engine: SpoofEngine
    @Environment(\.dismiss) private var dismiss

    @StateObject private var reader = SpeedReader()
    @Environment(\.scenePhase) private var phase

    private var automatic: Binding<Bool> {
        Binding(get: { engine.manualMPH == nil }, set: { automatic in
            engine.selectSpeed(automatic ? nil : engine.selectedMPH)
        })
    }

    private var mph: Binding<Double> {
        Binding(get: { Double(engine.selectedMPH) }, set: { engine.selectSpeed(Int($0.rounded())) })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Speed mode", selection: automatic) {
                        Text("Automatic").tag(true)
                        Text("Manual").tag(false)
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text(engine.manualMPH == nil ? "Manual preset" : "Selected speed")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(engine.selectedMPH) mph")
                            .font(.title3.weight(.semibold)).monospacedDigit()
                    }
                    Slider(value: mph, in: 1...Double(engine.travelMode.maximumMPH), step: 1)
                        .accessibilityLabel("Manual simulation speed")
                        .accessibilityValue("\(engine.selectedMPH) miles per hour")

                    HStack {
                        ForEach(engine.travelMode.presets, id: \.self) { value in
                            Button {
                                engine.selectSpeed(value)
                            } label: {
                                Text("\(value) mph").frame(maxWidth: .infinity, minHeight: 30)
                            }
                            .buttonStyle(.bordered)
                            .tint(engine.manualMPH == value ? Color.accentColor : Color.secondary)
                        }
                    }
                    Text(explanation)
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    diagnostics
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            .onAppear { if engine.isActive { reader.start() } }
            .onDisappear { reader.stop() }
            .onChange(of: phase) { _, newPhase in
                if newPhase != .active { reader.stop() }
                else if engine.isActive { reader.start() }
            }
            .navigationTitle("\(engine.travelMode.rawValue) speed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func mphText(_ value: Double?) -> String {
        guard let value else { return "Unavailable" }
        return String(format: "%.1f mph", value / 0.44704)
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Toggle("Smooth movement", isOn: $engine.smoothMovement)
                .font(.subheadline.weight(.semibold))
            Text(engine.smoothMovement ? "Up to 4 updates per second while moving." : "One update per second while moving.")
                .font(.caption).foregroundStyle(.secondary)

            if reader.listening {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    readings(at: context.date)
                }
                if !engine.isActive {
                    Button("End speed check") { reader.stop() }
                }
            } else {
                Button("Check iPhone speed") { reader.start() }
                Text("Read the current iOS feed without starting a route. Nothing is saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func readings(at now: Date) -> some View {
        let sample = reader.sample
        VStack(alignment: .leading, spacing: 6) {
            if engine.isActive {
                LabeledContent("Route speed", value: mphText(engine.currentSpeed))
                LabeledContent("Updates sent", value: engine.delivery.rate().map {
                    String(format: "%.1f / sec", $0)
                } ?? "Waiting…")
            }
            if let problem = reader.problem {
                Text(problem)
            } else if sample.fresh(at: now) {
                LabeledContent("iPhone speed", value: mphText(sample.speed))
                LabeledContent("From positions", value: mphText(sample.estimate))
                LabeledContent("Time between fixes", value: sample.gap.map {
                    String(format: "%.2f sec", $0)
                } ?? "Waiting…")
                if let simulated = sample.simulated {
                    LabeledContent("iOS simulation flag", value: simulated ? "Yes" : "No")
                }
                Text(sample.speed == nil
                     ? "iOS supplied a position without a valid speed. The estimate uses the last two positions."
                     : "The iPhone reading comes from Core Location. Other apps decide what to display.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(sample.timestamp == nil ? "Waiting for a fresh iPhone position…" : "No fresh iPhone position in 5 seconds.")
            }
        }
        .font(.subheadline.monospacedDigit())
    }

    private var explanation: String {
        if engine.paused { return "Route paused. Your speed choice takes effect when you resume." }
        if engine.manualMPH != nil {
            return "Fixed route speed. The joystick reaches this speed at full tilt. Changes apply on the next update."
        }
        let mode = engine.travelMode == .drive ? "Uses road speeds when available and slows for turns." : "Uses the usual \(engine.travelMode.rawValue.lowercased()) speed."
        return mode + " Drag the slider or tap a preset to switch to Manual."
    }
}
