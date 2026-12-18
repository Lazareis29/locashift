import SwiftUI

/// Speed choices apply immediately to the simulation, including an existing route.
struct SpeedSheet: View {
    @EnvironmentObject private var engine: SpoofEngine
    @Environment(\.dismiss) private var dismiss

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
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            .navigationTitle("\(engine.travelMode.rawValue) speed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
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
