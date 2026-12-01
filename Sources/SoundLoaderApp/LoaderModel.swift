import Foundation
import Observation
import SoundLoaderCore

struct AudioItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let duration: Double?
}

enum SampleRateChoice: Hashable, CaseIterable, Identifiable {
    case r4800, r6000, r8000, r10000, r12000, r16000, custom
    var id: Self { self }
    var label: String {
        switch self {
        case .r4800: return String(localized: "4.8 kHz")
        case .r6000: return "6 kHz"
        case .r8000: return "8 kHz"
        case .r10000: return "10 kHz"
        case .r12000: return "12 kHz"
        case .r16000: return "16 kHz"
        case .custom: return String(localized: "Custom")
        }
    }
    var fixedRate: UInt32? {
        switch self {
        case .r4800: return 4800
        case .r6000: return 6000
        case .r8000: return 8000
        case .r10000: return 10000
        case .r12000: return 12000
        case .r16000: return 16000
        case .custom: return nil
        }
    }
}

@MainActor
@Observable
final class LoaderModel {
    var items: [AudioItem] = []
    var selection: Set<AudioItem.ID> = []
    var rateChoice: SampleRateChoice = .r8000
    var customRate: Int = 8000
    var flashSize: FlashImage.FlashSize? = .mbit8
    var flashSizeDetected = false
    var status = String(localized: "Ready")
    var progress: Double?
    var isBusy = false
    var errorMessage: String?

    var makeProgrammer: @Sendable () throws -> FlashProgrammer = { try W55UDevice() }
    var encoder: SoundEncoder = MDPCMEncoder()

    var sampleRate: UInt32 { rateChoice.fixedRate ?? UInt32(clamping: max(1000, customRate)) }

    var totalDuration: Double { items.compactMap(\.duration).reduce(0, +) }

    var capacityText: String {
        guard let flashSize else { return String(localized: "Flash size unknown") }
        return String(localized: "Room for about \(flashSize.capacitySeconds(sampleRate: sampleRate)) s")
    }

    func add(urls: [URL]) {
        for url in urls where AudioDecoder.fileExtensions.contains(url.pathExtension.lowercased()) {
            guard items.count < FlashImage.maxSounds else {
                errorMessage = String(localized: "At most \(FlashImage.maxSounds) audio files are possible.")
                return
            }
            items.append(AudioItem(url: url, duration: AudioDecoder.duration(url: url)))
        }
    }

    func removeSelected() {
        items.removeAll { selection.contains($0.id) }
        selection.removeAll()
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
    }

    func readFlashSize() {
        runBusy(String(localized: "Reading flash ID …")) { [makeProgrammer] in
            let dev = try makeProgrammer()
            defer { dev.close() }
            return try dev.readFlashBlocks()
        } completion: { blocks in
            if let blocks, let size = FlashImage.FlashSize(rawValue: blocks) {
                self.flashSize = size
                self.flashSizeDetected = true
                self.status = String(localized: "Flash detected: \(size.label)")
            } else {
                self.flashSizeDetected = false
                self.status = String(localized: "Cannot read flash ID – please choose the size manually")
            }
        }
    }

    func write() {
        guard let flashSize else { errorMessage = String(localized: "Please choose the flash size first."); return }
        let files = items.map(\.url)
        let rate = sampleRate
        let loader = Loader(encoder: encoder)
        runBusy(String(localized: "Converting …")) { [makeProgrammer] in
            let image = try loader.buildImage(files: files, sampleRate: rate) { step in
                Task { @MainActor in self.show(step) }
            }
            let dev = try makeProgrammer()
            defer { dev.close() }
            try Loader.write(image: image, flash: flashSize, to: dev) { step in
                Task { @MainActor in self.show(step) }
            }
        } completion: { _ in
            self.status = String(localized: "Write successful")
        }
    }

    private func show(_ step: Loader.Step) {
        switch step {
        case let .converting(name): status = String(localized: "Converting \(name) …"); progress = nil
        case .packing: status = String(localized: "Packing audio files …")
        case .connecting: status = String(localized: "Connecting to SPI flash …")
        case .erasing: status = String(localized: "Erasing flash …")
        case let .programming(p): status = String(localized: "Writing … \(Int(p * 100)) %"); progress = p
        case .done: status = String(localized: "Done"); progress = 1
        }
    }

    private func runBusy<T: Sendable>(_ startStatus: String,
                                      work: @escaping @Sendable () throws -> T,
                                      completion: @escaping @MainActor (T) -> Void) {
        isBusy = true
        status = startStatus
        progress = nil
        Task.detached {
            let result = Result { try work() }
            await MainActor.run {
                self.isBusy = false
                self.progress = nil
                switch result {
                case let .success(value): completion(value)
                case let .failure(error):
                    self.status = String(localized: "Error")
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
