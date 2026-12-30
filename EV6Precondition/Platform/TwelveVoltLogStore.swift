import Foundation
import PreconditionKit
import UIKit

/// Battery changes, load tests, failed starts and code scans, every car, kept on the phone.
@MainActor
@Observable
final class TwelveVoltLogStore {
    static let shared = TwelveVoltLogStore()

    private(set) var log = TwelveVoltLog()
    private let store: JSONFileStore<TwelveVoltLog>

    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("EV6Precondition", isDirectory: true)

    init() {
        store = JSONFileStore(url: Self.folder.appendingPathComponent("twelve-volt-log.json"), default: TwelveVoltLog(),
                              merge: { TwelveVoltLog.merging(file: $0, mine: $1) })
    }

    @ObservationIgnored private var loaded = false

    func load() async {
        let file = await store.load()
        // Anything added before the file was read goes on top of it, and is saved with it.
        let early = log
        log = TwelveVoltLog.merging(file: file, mine: early)
        loaded = true
        if !early.isEmpty { save() }
    }

    func edit(_ change: (inout TwelveVoltLog) -> Void) {
        let before = log
        change(&log)
        guard log != before, loaded else { return }
        save()
    }

    private func save() {
        let value = log
        Task {
            let saved = await store.save(value)
            // A file unreadable at launch has been merged in; anything newer here still wins.
            if saved != value { log = TwelveVoltLog.merging(file: saved, mine: log) }
        }
    }

    /// Records made while this car's VIN hadn't been read go back to it.
    func reunite(vin: String, others: Set<String>) {
        guard let joined = log.reuniting(vin: vin, others: others) else { return }
        edit { $0 = joined }
    }

    /// "It failed to start" used to be a single date for each car.
    func adoptFailedStarts() {
        let key = "failedStarts"
        guard let old = UserDefaults.standard.dictionary(forKey: key) else { return }
        edit { log in
            for (car, date) in old {
                guard let date = date as? Date else { continue }
                log.incidents.append(StartIncident(car: car, date: date, addedLater: true))
            }
        }
        UserDefaults.standard.removeObject(forKey: key)
    }

    // MARK: Photos

    private static let photos = folder.appendingPathComponent("photos", isDirectory: true)

    static func photo(_ name: String?) -> UIImage? {
        guard let name else { return nil }
        return UIImage(contentsOfFile: photos.appendingPathComponent(name).path)
    }

    /// Saves a smaller copy and returns its name.
    static func save(photo data: Data) -> String? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Drawn again, so where and when it was taken isn't kept with it.
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = small.jpegData(compressionQuality: 0.8) else { return nil }
        let name = UUID().uuidString + ".jpg"
        do {
            try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
            try jpeg.write(to: photos.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func deletePhoto(_ name: String?) {
        guard let name else { return }
        try? FileManager.default.removeItem(at: photos.appendingPathComponent(name))
    }
}
