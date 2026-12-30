import SwiftUI

/// What each release brought, newest first. Every build with something you'd use adds one at the top.
enum WhatsNew {
    struct Release: Identifiable {
        let number: Int
        let title: String
        let items: [Item]
        var id: Int { number }
    }

    struct Item: Identifiable {
        let icon: String
        let title: String
        let detail: String
        var id: String { title }

        init(_ icon: String, _ title: String, _ detail: String) {
            self.icon = icon
            self.title = title
            self.detail = detail
        }
    }

    static let releases: [Release] = [
        Release(number: 10, title: "No more blaming the battery", items: [
            Item("powersleep", "Awake means can't judge", "A good battery and a brand-new one read the same with the car awake, so the app no longer draws anything from it. It judges only the first reading after you confirm 3 hours parked, and calls it low charge, with every possible cause."),
            Item("exclamationmark.triangle.fill", "It won't start", "Big, simple steps for a car that won't start. It records the voltage straight away and the codes once the car answers. On the Car tab when not connected, and on the 12 V screen."),
            Item("minus.plus.batteryblock.fill", "Battery changes and load tests", "Record a new battery and any load test, with a photo. History is labelled by battery, and the app watches for the charge % coming back."),
            Item("clock.arrow.circlepath", "Code history", "Every scan is kept with its date. A code that has gone says No longer present, and you can add ones from before."),
            Item("bolt.car.fill", "Charging check", "Plugged in and charging, the 12 V screen says whether the 12 V battery is being topped up too, or that it can't confirm it."),
            Item("doc.text.fill", "Full report for the dealer", "Timeline, incidents, voltages, load tests, codes and battery changes in one PDF, with the app's own conclusions kept separate. It's in the share menu on the 12 V screen."),
        ]),
        Release(number: 9, title: "Your whole history, in one place", items: [
            Item("tray.full", "Missing entries come back", "An entry saved when the car's VIN hadn't been read was filed under a different car. Those are returned to your history, and an unread VIN no longer looks like a new car."),
            Item("doc.richtext", "Reports without cut-off lines", "Long history lines wrap in the PDF."),
            Item("chart.xyaxis.line", "Steadier voltage graphs", "12 V graphs always span at least half a volt, so tiny noise no longer looks like a dip."),
        ]),
        Release(number: 8, title: "History that tells the truth", items: [
            Item("clock.arrow.circlepath", "A new entry when the car changes", "Driving, charging and off are each kept as their own entry, with the time of the readings shown. Before, a later reading could appear under an earlier time."),
            Item("bolt.batteryblock", "Main battery voltage is back", "Where the power goes shows the voltage going into the ICCU again."),
        ]),
        Release(number: 7, title: "Rested, or just charged?", items: [
            Item("clock.badge.exclamationmark", "Low, but not rested", "A low reading with the car awake or just used says to check again after a few hours, instead of calling the battery low."),
            Item("bolt.badge.clock", "Recently charging", "Charging and driving top up the 12 V battery, so a good reading soon after isn't called healthy. The app notices when it can, and you can mark charging it didn't see."),
            Item("exclamationmark.arrow.circlepath", "Mark a failed start", "Tell the app when the car wouldn't start. It goes in the report, and the load test advice stays up."),
        ]),
        Release(number: 6, title: "A start-up test that catches the start", items: [
            Item("bolt.car.fill", "Records every start", "The test keeps going however low the battery, catches Start even if you press it early, and fills in the lowest voltage and the time to READY."),
            Item("dial.low", "Uses your adapter's correction", "The start-up test corrects the voltage before judging it. Until your adapter has been checked, it shows the figure as uncalibrated instead of calling it too low."),
        ]),
        Release(number: 5, title: "Fixed on a real drive", items: [
            Item("car.fill", "READY when you're driving", "The first version looked at flags these cars never set. READY now comes from the gear, movement, and the high-voltage system. If the car is clearly charging its 12 V battery, the app says so even when it can't tell READY."),
            Item("dial.low", "Your adapter, corrected", "Adapters can read a volt out. The app compares yours with the car's own figures, corrects it, and won't call a battery low or flat until it has."),
            Item("arrow.triangle.2.circlepath", "Gets the car back by itself", "If the modules stop answering, the status says Adapter only, and the app sets the adapter up again without you reconnecting."),
            Item("exclamationmark.triangle", "Charging management codes", "The VCMS module is now read, and any module that didn't answer is named rather than counted as clear."),
            Item("chart.xyaxis.line", "Honest graphs", "Lines break where nothing was read."),
        ]),
        Release(number: 4, title: "The 12 V battery, explained", items: [
            Item("minus.plus.batteryblock.fill", "Is it charging?", "A new 12 V card and screen show whether the car is charging its 12 V battery, how the battery looks, the numbers behind the verdict and what couldn't be checked."),
            Item("powerplug", "Works when the car won't start", "The adapter's own voltage reading shows even with the car asleep, and a guided start-up test records how far the voltage drops."),
            Item("doc.richtext", "Evidence to show a dealer", "Each visit is kept in a history, and shares as a PDF with the readings, codes and mileage. Your VIN is masked unless you include it."),
            Item("number", "Raw data", "Every reply byte by byte, searchable by module, identifier, name, value or hex, with JSON and CSV export (More › Raw data)."),
            Item("exclamationmark.triangle", "Better trouble codes", "Permanent codes, clear active or stored labels, a 12 V and charging quick scan, a code list to save before clearing, and gentler scans of the brakes and steering."),
            Item("magnifyingglass", "Search all sensors", "By group, module or identifier as well as name: try 12 V system or 7E5."),
        ]),
        Release(number: 3, title: "Sharper and steadier", items: [
            Item("flag.checkered", "Lap timer, armed on the line", "Stop on your line and tap Arm: it's set as you drive off, the first lap counts from there, and every lap is saved as you go."),
            Item("stopwatch", "Truer run times", "Each speed reading is timed when it arrived, standing starts ignore a creep to the line, and a dropped connection ends the attempt instead of leaving the clock running."),
            Item("antenna.radiowaves.left.and.right", "More cars connect", "Cars that don't answer on the usual CAN bus are found on the other OBD-II protocols, and codes are read from every module that answers."),
            Item("battery.100percent.bolt", "Battery report you can trust", "Cell readings are checked for gaps, judged in the BMS's 20 mV steps, and kept per car. Demo reads are marked and never saved."),
            Item("bolt.car", "Charges that survive", "A charge in progress is kept if the app stops, and carries on as the same charge after the phone locks or the adapter drops (for up to 3 hours). Energy added comes from the battery's own counter when it can."),
            Item("wifi.exclamationmark", "Honest connection status", "Notices when the adapter or Bluetooth drops, never hangs on Connecting, and stops showing old readings as live."),
            Item("car.side", "Demo stays demo", "The demo car no longer changes your car, VIN, battery history or personal bests."),
            Item("record.circle", "Long recordings", "Live data recordings are written to the file as they go, and each car type keeps its own sensor picks."),
        ]),
        Release(number: 2, title: "Ready for any car", items: [
            Item("car.fill", "Your car, live", "A drawing of your car built from its own data: the battery filling with charge, tyre pressures at each wheel, and power flowing to the motors or in from the charger."),
            Item("checkmark.seal", "Every E-GMP car, detected", "Kia EV6 and EV9, Hyundai Ioniq 5, 5 N, 6 and 9, Genesis GV60 and Electrified GV70, recognised from the VIN when you connect, with the right battery size."),
            Item("gauge.with.dots.needle.67percent", "Any other car too", "Speed, engine data, emission codes and performance timing on almost any car with standard OBD-II."),
            Item("bolt.car", "Charge curves", "Plug in with the Car tab or More › Charging open to record the charge: power against charge, energy added and battery temperature."),
            Item("hand.raised", "Privacy and safety", "Nothing leaves your phone. A short safety note before timing, and credits for the open-source data behind the decoding."),
        ]),
        Release(number: 1, title: "A proper EV scanner", items: [
            Item("stopwatch", "Performance timing", "0–60, 0–100 km/h, ¼ mile, standing mile, in-gear pulls and braking, timed from the car's own speed readings with splits, trap speed and power."),
            Item("flag.pattern.checkered.2.crossed", "Lap timer", "Set a start/finish line by driving across it; laps, best lap and a live delta from GPS."),
            Item("battery.100percent.bolt", "Battery report", "State of health, every cell, temperatures and lifetime totals, and a PDF report to share."),
            Item("exclamationmark.triangle", "Trouble codes", "Read and clear codes from every module, explained."),
            Item("car.side", "Demo car", "No adapter? Try everything with a simulated EV6 (More › Use the demo car)."),
        ]),
    ]

    static var latest: Int { releases.first?.number ?? 0 }
}

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(WhatsNew.releases) { release in
                    Section(release.title) {
                        ForEach(release.items) { item in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: item.icon)
                                    .font(.title3)
                                    .foregroundStyle(.red)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).font(.headline)
                                    Text(item.detail).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("What's new")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
