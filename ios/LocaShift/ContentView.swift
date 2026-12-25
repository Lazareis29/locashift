import MapKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var engine: SpoofEngine
    @EnvironmentObject private var places: PlacesStore
    @EnvironmentObject private var real: RealLocation

    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var pin: CLLocationCoordinate2D?
    @State private var query = ""
    @State private var showSetup = false
    @State private var showSpeed = false
    @State private var showSaved = false
    @State private var showJoystick = false
    @State private var askSaveName = false
    @State private var saveName = ""
    @State private var bigJump: BigJump?
    @State private var toast: String?
    @State private var routing = false
    @State private var routeTask: Task<Void, Never>?
    @State private var hasPairing = PairingStore.exists
    @StateObject private var feed = LimitFeed()
    @Environment(\.scenePhase) private var scenePhase

    struct BigJump: Identifiable {
        let id = UUID()
        let target: CLLocationCoordinate2D
        let km: Double
    }

    var body: some View {
        ZStack {
            map
            VStack(spacing: 8) {
                searchBar
                statusPill
                if !hasPairing { setupBanner }
                Spacer()
                if showJoystick {
                    HStack {
                        Spacer()
                        JoystickView { b, m in
                            if m >= 0.1 && routing { cancelRoute() }
                            engine.setJoystick(bearing: b, magnitude: m)
                        }
                            .frame(width: 150, height: 150)
                    }
                }
                controls
            }
            .padding(12)

            if let toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.black.opacity(0.8), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.bottom, 306)
                }
                .transition(.opacity)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { hasPairing = PairingStore.exists }
        }
        .sheet(isPresented: $showSetup, onDismiss: { hasPairing = PairingStore.exists }) {
            SetupView()
        }
        .sheet(isPresented: $showSpeed) {
            SpeedSheet()
                .presentationDetents([.height(585), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSaved) { savedSheet }
        .alert("Save this spot", isPresented: $askSaveName) {
            TextField("Name (e.g. Library)", text: $saveName)
            Button("Save") { saveSpot() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "That's a big jump",
            isPresented: Binding(get: { bigJump != nil }, set: { if !$0 { bigJump = nil } }),
            titleVisibility: .visible,
            presenting: bigJump
        ) { jump in
            Button("Drive there") {
                engine.travelMode = .drive
                startTravel(to: jump.target)
            }
            Button("Teleport anyway") { cancelRoute(); engine.teleport(to: jump.target) }
            Button("Cancel", role: .cancel) {}
        } message: { jump in
            Text(String(format: "That spot is %.1f km away. Driving there would take about %@. Jumping there instantly can look strange on Life360's map.",
                        jump.km, Geo.formatDuration(seconds: jump.km / 60 * 3600)))
        }
    }

    // MARK: - Map

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if let pin {
                    Marker("Pin", coordinate: pin).tint(.red)
                }
                if engine.remainingRoute.count > 1 {
                    MapPolyline(coordinates: engine.remainingRoute)
                        .stroke(.purple, lineWidth: 5)
                }
                if engine.isActive, let p = engine.position {
                    Annotation("Fake location", coordinate: p) {
                        Circle()
                            .fill(Color.purple)
                            .frame(width: 22, height: 22)
                            .overlay(Circle().stroke(.white, lineWidth: 4))
                            .shadow(radius: 3)
                    }
                }
            }
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .onTapGesture { point in
                if let c = proxy.convert(point, from: .local) { pin = c }
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - Top

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search a place or paste lat, lng", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await search() } }
            Button {
                showSetup = true
            } label: {
                Image(systemName: "gearshape")
            }
        }
        .padding(12)
        .background(.regularMaterial, in: Capsule())
    }

    private var statusPill: some View {
        HStack {
            Button { showSetup = true } label: {
                Text(statusText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(statusColor.opacity(0.9), in: Capsule())
                .lineLimit(3)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens connection details and repair options")
            Spacer()
        }
    }

    private var statusText: String {
        if engine.stopping { return "Restoring real GPS…" }
        if engine.clearPending { return "STOP unconfirmed · Tap for details" }
        if engine.lastError != nil { return "Connection failed · Tap to repair" }
        if engine.checking { return engine.detail }
        if routing { return "Finding a route…" }
        if !engine.isActive {
            return engine.verifiedPort == nil ? "Fake location is OFF (real GPS)" : "Ready · Real GPS"
        }
        if !engine.connected { return "Connecting to iPhone…" }
        guard let p = engine.position else { return "FAKE ON" }
        let mode: String
        switch engine.mode {
        case .travel: mode = engine.paused ? "paused" : "traveling"
        case .joystick: mode = "joystick"
        default: mode = "holding"
        }
        var text = String(format: "FAKE ON · %.5f, %.5f · %@ · %.0f mph", p.latitude, p.longitude, mode, engine.currentSpeed * 2.23694)
        if let limit = engine.currentLimit {
            text += String(format: " · %@ %.0f mph", engine.currentLimitPosted ? "limit" : "road speed", limit * 2.23694)
        }
        return text
    }

    private var statusColor: Color {
        if engine.lastError != nil { return .red }
        if engine.busy { return .orange }
        if !engine.isActive { return engine.verifiedPort == nil ? .gray : .green }
        return engine.connected ? .purple : .orange
    }

    private var setupBanner: some View {
        Button {
            showSetup = true
        } label: {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("One-time setup needed: import your pairing file")
                    .font(.footnote.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right")
            }
            .padding(12)
            .background(.yellow.opacity(0.9), in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(.black)
        }
    }

    // MARK: - Bottom controls

    private var controls: some View {
        VStack(spacing: 8) {
            Picker("Speed", selection: $engine.travelMode) {
                ForEach(TravelMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 12) {
                Button { showSpeed = true } label: {
                    Label(engine.manualMPH.map { "Speed · " + String($0) + " mph" } ?? "Speed · Auto",
                          systemImage: "speedometer")
                        .monospacedDigit()
                        .frame(minHeight: 40)
                }
                Spacer()
                if engine.mode == .travel {
                    Button { engine.togglePause() } label: {
                        Label(engine.paused ? "Resume" : "Pause", systemImage: engine.paused ? "play.fill" : "pause.fill")
                            .frame(minHeight: 40)
                    }
                    .disabled(routing)
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 4)

            HStack(spacing: 8) {
                Button("Teleport here") { teleportPressed() }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                Button("Travel here") { travelPressed() }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
            }
            HStack(spacing: 8) {
                Button("Saved") { showSaved = true }.frame(maxWidth: .infinity)
                Button("Save spot") {
                    saveName = ""
                    askSaveName = true
                }.frame(maxWidth: .infinity)
                Button(showJoystick ? "Hide stick" : "Joystick") { toggleJoystick() }
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
Button(feed.running ? "End real drive" : "Real drive (only shows speed limit)") {
                if feed.running {
                    feed.stop()
                } else {
                    cancelRoute()
                    showJoystick = false
                    engine.stop()
                    feed.start()
                }
            }
            .buttonStyle(.bordered)
            .tint(.blue)
            .disabled(engine.stopping || routing)

            if !feed.status.isEmpty {
                Text(feed.status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(role: .destructive) {
                cancelRoute()
                showJoystick = false
                engine.stop()
            } label: {
                Text(engine.clearPending ? "Retry STOP" : "STOP: back to real location")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled((!engine.isActive && !engine.clearPending) || engine.stopping)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var savedSheet: some View {
        NavigationStack {
            List {
                if places.places.isEmpty {
                    Text("No saved spots yet. Drop a pin and tap Save spot.")
                        .foregroundStyle(.secondary)
                }
                ForEach(places.places) { place in
                    Button(place.name) {
                        setPinAndFocus(place.coordinate)
                        showSaved = false
                    }
                }
                .onDelete { places.remove(at: $0) }
            }
            .navigationTitle("Saved spots")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showSaved = false }
                }
            }
        }
    }

    // MARK: - Actions

    private func ready() -> Bool {
        if engine.stopping || engine.clearPending {
            flash("Finish stopping the previous session first")
            return false
        }
        if engine.isActive && engine.lastError != nil {
            showSetup = true
            return false
        }
        hasPairing = PairingStore.exists
        if !hasPairing {
            showSetup = true
            return false
        }
        return true
    }

    /// Where "you" currently are: the fake spot if faking, otherwise the real GPS.
    private var currentReference: CLLocationCoordinate2D? {
        engine.isActive ? engine.position : real.coordinate
    }

    private func teleportPressed() {
        guard let target = pin else { return flash("Tap the map to drop a pin first") }
        guard ready() else { return }
        if let from = currentReference {
            let km = Geo.distance(from, target) / 1000
            if km > 2 {
                bigJump = BigJump(target: target, km: km)
                return
            }
        }
        cancelRoute()
        engine.teleport(to: target)
    }

    private func travelPressed() {
        guard let target = pin else { return flash("Tap the map to drop a pin first") }
        guard ready() else { return }
        startTravel(to: target)
    }

    private func cancelRoute() {
        routeTask?.cancel()
        routeTask = nil
        routing = false
    }

    private func startTravel(to target: CLLocationCoordinate2D) {
        cancelRoute()
        guard let from = currentReference else {
            flash("No starting point known, so I teleported you there instead")
            engine.teleport(to: target)
            return
        }
        if !engine.isActive { engine.teleport(to: from) }
        let start = engine.position ?? from
        let mode = engine.travelMode
        routing = true
        routeTask = Task { @MainActor in
            do {
                let r = try await RouteFinder.route(from: start, to: target, mode: mode)
                guard !Task.isCancelled, engine.isActive else { return }
                engine.travel(along: r.points, averageSpeed: r.averageSpeed, speeds: r.speeds, posted: r.posted)
                let secs = engine.manualMPS.map { r.distance / $0 } ?? (mode == .drive ? r.expectedTime : r.distance / mode.speed)
                let limits = engine.manualMPH == nil && r.posted != nil ? " · following speed limits" : ""
                flash(String(format: "Route: %.1f mi, about %@%@", r.distance / 1609.34, Geo.formatDuration(seconds: secs), limits))
            } catch {
                guard !Task.isCancelled, engine.isActive else { return }
                engine.travel(along: [target], averageSpeed: nil)
                flash("Couldn't get a road route, so going in a straight line")
            }
            routing = false
        }
    }

    private func toggleJoystick() {
        if showJoystick {
            showJoystick = false
            return
        }
        guard ready() else { return }
        if !engine.isActive {
            guard let start = pin ?? currentReference else { return flash("Drop a pin first") }
            engine.teleport(to: start)
        }
        cancelRoute()
        showJoystick = true
    }

    private func saveSpot() {
        guard let p = pin ?? engine.position else { return flash("Drop a pin first") }
        let name = saveName.trimmingCharacters(in: .whitespaces)
        places.add(Place(name: name.isEmpty ? String(format: "%.4f, %.4f", p.latitude, p.longitude) : name,
                         lat: p.latitude, lon: p.longitude))
        flash("Saved")
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        if let c = Geo.parseLatLng(q) {
            setPinAndFocus(c)
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = q
        if let c = currentReference {
            request.region = MKCoordinateRegion(center: c, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        do {
            let response = try await MKLocalSearch(request: request).start()
            if let item = response.mapItems.first {
                setPinAndFocus(item.placemark.coordinate)
            } else {
                flash("No match for \"\(q)\"")
            }
        } catch {
            flash("No match for \"\(q)\"")
        }
    }

    private func setPinAndFocus(_ c: CLLocationCoordinate2D) {
        pin = c
        withAnimation {
            camera = .region(MKCoordinateRegion(center: c, latitudinalMeters: 1500, longitudinalMeters: 1500))
        }
    }

    private func flash(_ message: String) {
        withAnimation { toast = message }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            withAnimation { if toast == message { toast = nil } }
        }
    }
}
