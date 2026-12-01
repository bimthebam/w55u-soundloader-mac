import SoundLoaderCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: LoaderModel
    @State private var showImporter = false

    var body: some View {
        HSplitView {
            fileList
                .frame(minWidth: 340)
            settings
                .frame(width: 240)
        }
        .safeAreaInset(edge: .bottom) { statusBar }
        .disabled(model.isBusy)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { model.add(urls: urls) }
        }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task { model.readFlashSize() }
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            List(selection: $model.selection) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    HStack {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let d = item.duration {
                            Text(Self.format(d)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .tag(item.id)
                }
                .onMove(perform: model.move)
            }
            .overlay {
                if model.items.isEmpty {
                    ContentUnavailableView("No Audio Files", systemImage: "waveform",
                                           description: Text("Drag files here or click “Add”."))
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                model.add(urls: urls)
                return true
            }
            .onDeleteCommand(perform: model.removeSelected)

            HStack {
                Button { showImporter = true } label: { Label("Add", systemImage: "plus") }
                Button(role: .destructive, action: model.removeSelected) { Label("Remove", systemImage: "minus") }
                    .disabled(model.selection.isEmpty)
                Spacer()
                Text("\(model.items.count) files · \(Self.format(model.totalDuration))").foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private var settings: some View {
        Form {
            Section("Flash Size") {
                Picker("Size", selection: $model.flashSize) {
                    ForEach(FlashImage.FlashSize.allCases) { Text($0.label).tag(Optional($0)) }
                }
                .labelsHidden()
                Button("Read from Device", action: model.readFlashSize)
                if model.flashSizeDetected {
                    Label("Detected automatically", systemImage: "checkmark.circle").foregroundStyle(.green).font(.caption)
                }
            }
            Section("Sample Rate") {
                Picker("Rate", selection: $model.rateChoice) {
                    ForEach(SampleRateChoice.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                if model.rateChoice == .custom {
                    TextField("Hz", value: $model.customRate, format: .number)
                }
                Text(model.capacityText).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button(action: model.write) {
                    Label("Write to Device", systemImage: "square.and.arrow.down.on.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.items.isEmpty || model.flashSize == nil)
            }
        }
        .formStyle(.grouped)
    }

    private var statusBar: some View {
        HStack {
            if model.isBusy && model.progress == nil { ProgressView().controlSize(.small) }
            Text(model.status).lineLimit(1)
            Spacer()
            if let p = model.progress { ProgressView(value: p).frame(width: 160) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    static func format(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
