// Oberfläche im Stil des Mockups.
import SwiftUI

private let orange = Color(red: 1, green: 0.62, blue: 0.2)

struct VolumeSlider: View {
    let value: Double                 // 0...200
    let change: (Double) -> Void
    let ended: () -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width - 16
            let x = w * value / 200
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.16)).frame(width: w, height: 6)
                Capsule().fill(.white.opacity(0.93)).frame(width: min(x, w / 2), height: 6)
                if value > 100 {
                    Rectangle().fill(orange).frame(width: x - w / 2, height: 6).offset(x: w / 2)
                }
                // Striche an den Einrastpunkten 50, 100 und 150 %
                ForEach([0.25, 0.5, 0.75], id: \.self) { mark in
                    Rectangle().fill(.white.opacity(mark == 0.5 ? 0.45 : 0.3))
                        .frame(width: 2, height: mark == 0.5 ? 14 : 10).offset(x: w * mark - 1)
                }
                Circle().fill(.white).frame(width: 16, height: 16).offset(x: x - 8)
            }
            .frame(width: w, height: 22, alignment: .leading)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in change(Double((g.location.x - 8) / w) * 200) }
                .onEnded { _ in ended() })
        }
        .frame(height: 22)
    }
}

private struct Percent: View {
    let value: Double
    var body: some View {
        Text("\(Int(value.rounded())) %")
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .foregroundStyle(value > 100 ? orange : .white.opacity(0.65))
    }
}

private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.55))
            .padding(.leading, 10)
    }
}

private struct AppIcon: View {
    let id: String
    var body: some View {
        if id == "system" {
            Image(systemName: "bell.fill")
                .font(.system(size: 14))
                .frame(width: 34, height: 34)
                .background(Circle().fill(.white.opacity(0.10)))
                .frame(width: 38, height: 38)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: id)).resizable().frame(width: 38, height: 38)
        }
    }
}

struct PanelView: View {
    @ObservedObject var mixer: Mixer

    private var current: OutputDevice? { mixer.devices.first { $0.id == mixer.currentDevice } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ton").font(.system(size: 19, weight: .semibold)).padding(.leading, 10)

            HStack(spacing: 8) {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.white.opacity(0.7)).frame(width: 30)
                VolumeSlider(value: mixer.master, change: { mixer.setMaster($0) }, ended: { mixer.endDrag() })
                Percent(value: mixer.master).frame(width: 46, alignment: .trailing)
            }
            .padding(.trailing, 10)

            if mixer.permission == .denied { permissionHint }

            SectionTitle(text: "Ausgabe")
            outputRow
            if mixer.outputsExpanded { outputList.transition(.opacity) }

            SectionTitle(text: "Apps")
            if mixer.apps.isEmpty {
                Text("Gerade spielt nichts").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).padding(.leading, 10)
            }
            appList
        }
        .padding(14)
        .padding(.top, 6)
        .frame(width: 400)
        .foregroundStyle(.white)
        .background(RoundedRectangle(cornerRadius: 26).fill(Color(red: 0.09, green: 0.09, blue: 0.10).opacity(0.96)))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var appList: some View {
        VStack(spacing: 10) {
            ForEach(mixer.apps) { app in
                HStack(spacing: 10) {
                    AppIcon(id: app.id)
                    VStack(spacing: 2) {
                        HStack {
                            Text(app.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Spacer()
                            Percent(value: app.percent)
                        }
                        .padding(.horizontal, 8)
                        VolumeSlider(value: app.percent, change: { mixer.setVolume(app.id, $0) }, ended: { mixer.endDrag() })
                    }
                    resetButton(app)
                }
                .padding(.leading, 8)
                .padding(.trailing, 2)
            }
        }
    }

    /// Setzt die App zurück auf 100 %; ausgegraut, wenn sie schon dort steht.
    private func resetButton(_ app: AppEntry) -> some View {
        let changed = app.percent != 100
        return Button { mixer.setVolume(app.id, 100); mixer.endDrag() } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(changed ? 0.9 : 0.25))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white.opacity(changed ? 0.14 : 0.05)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!changed)
        .help("Auf 100 % zurücksetzen")
    }

    private var outputRow: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { mixer.outputsExpanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: current?.symbol ?? "speaker.slash").frame(width: 28)
                Text(current?.name ?? "Keine Ausgabe").font(.system(size: 15, weight: .medium)).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(mixer.outputsExpanded ? 180 : 0))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var outputList: some View {
        VStack(spacing: 4) {
            ForEach(mixer.devices) { d in
                let selected = d.id == mixer.currentDevice
                Button { mixer.select(d) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: d.symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(selected ? .black : .white.opacity(0.85))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(.white.opacity(selected ? 0.93 : 0.10)))
                        Text(d.name).font(.system(size: 15)).lineLimit(1)
                            .foregroundStyle(.white.opacity(selected ? 1 : 0.78))
                        Spacer()
                        if selected { Image(systemName: "checkmark") }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var permissionHint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tonregler darf den App-Ton noch nicht abgreifen.").font(.system(size: 13, weight: .medium))
            Button("Einstellungen öffnen") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(orange.opacity(0.25)))
    }
}
