import SwiftUI

/// Draws a report's cards onto A4 pages with a shared header, caveat and footer.
@MainActor
enum ReportPDF {
    static let page = CGSize(width: 595, height: 842)
    static let margin: CGFloat = 36
    static let gap: CGFloat = 14
    /// Text size the PDF lays out at, whatever the phone's text size is set to.
    static let typeSize = DynamicTypeSize.large

    /// Each section starts a new page; its cards then flow onto as many as they need. `demo` stamps every
    /// page as simulated.
    static func write(title: String, fileName: String, car: String, date: Date, caveat: String, sections: [[AnyView]], demo: Bool) -> URL? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(demo ? "DEMO " : "")\(car) \(fileName) \(f.string(from: date)).pdf")
        var box = CGRect(origin: .zero, size: page)
        guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else { return nil }
        let generated = Date()
        let room = page.height - 2 * margin - height(of: PageChrome(title: title, caveat: caveat, car: car, date: date, generated: generated, number: 9, of: 9, demo: demo)) - 2 * gap
        let pages = sections.flatMap { paginate($0, room: room) }
        for (i, cards) in pages.enumerated() {
            let view = PageFrame(title: title, caveat: caveat, number: i + 1, of: pages.count, car: car, date: date, generated: generated, demo: demo) {
                VStack(alignment: .leading, spacing: gap) {
                    // At its full height: squeezed, a card would cut its text short.
                    ForEach(cards.indices, id: \.self) { cards[$0].fixedSize(horizontal: false, vertical: true) }
                }
            }
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(page)
            renderer.render { _, draw in
                pdf.beginPDFPage(nil)
                draw(pdf)
                pdf.endPDFPage()
            }
        }
        pdf.closePDF()
        return url
    }

    /// Fills pages in order, moving a card to the next page when it would run past the caveat and footer.
    private static func paginate(_ cards: [AnyView], room: CGFloat) -> [[AnyView]] {
        var pages: [[AnyView]] = []
        var current: [AnyView] = []
        var used: CGFloat = 0
        for card in cards {
            let h = height(of: card)
            let needed = current.isEmpty ? h : used + gap + h
            if !current.isEmpty && needed > room {
                pages.append(current)
                current = [card]
                used = h
            } else {
                current.append(card)
                used = needed
            }
        }
        if !current.isEmpty { pages.append(current) }
        return pages
    }

    /// Height of a view laid out at the page's content width, as it will be drawn in the PDF.
    private static func height(of view: some View) -> CGFloat {
        let width = page.width - 2 * margin
        let renderer = ImageRenderer(content: view
            .frame(width: width, alignment: .leading)
            .dynamicTypeSize(typeSize)
            .environment(\.colorScheme, .light))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        var h: CGFloat = 0
        renderer.render { size, _ in h = size.height }
        return h
    }
}

/// White A4 with the header and footer.
private struct PageFrame<Content: View>: View {
    let title: String
    let caveat: String
    let number: Int
    let of: Int
    let car: String
    let date: Date
    let generated: Date
    let demo: Bool
    let content: Content

    init(title: String, caveat: String, number: Int, of: Int, car: String, date: Date, generated: Date, demo: Bool, @ViewBuilder content: () -> Content) {
        self.title = title
        self.caveat = caveat
        self.number = number
        self.of = of
        self.car = car
        self.date = date
        self.generated = generated
        self.demo = demo
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ReportPDF.gap) {
            PageHeader(title: title, car: car, date: date, demo: demo)
            content
            Spacer(minLength: 0)
            PageFooter(caveat: caveat, generated: generated, number: number, of: of, demo: demo)
        }
        .padding(ReportPDF.margin)
        .frame(width: ReportPDF.page.width, height: ReportPDF.page.height, alignment: .topLeading)
        .background(Color.white)
        .dynamicTypeSize(ReportPDF.typeSize)
        .environment(\.colorScheme, .light)
        .foregroundStyle(Color.black)
    }
}

/// The header and footer alone, measured to work out how much room a page has for cards.
private struct PageChrome: View {
    let title: String
    let caveat: String
    let car: String
    let date: Date
    let generated: Date
    let number: Int
    let of: Int
    let demo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: ReportPDF.gap) {
            PageHeader(title: title, car: car, date: date, demo: demo)
            PageFooter(caveat: caveat, generated: generated, number: number, of: of, demo: demo)
        }
    }
}

private struct PageHeader: View {
    let title: String
    let car: String
    let date: Date
    let demo: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title.uppercased()).font(.system(size: 18, weight: .heavy)).tracking(3)
                Text("\(car) · read \(date.formatted(date: .long, time: .shortened))").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(AppInfo.name.uppercased()).font(.system(size: 10, weight: .bold)).tracking(2).foregroundStyle(.red)
        }
        Rectangle().fill(Color.red).frame(height: 2)
        if demo {
            Text("DEMO DATA – not a real vehicle. Simulated readings from the app's demo car.")
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.orange, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

private struct PageFooter: View {
    let caveat: String
    let generated: Date
    let number: Int
    let of: Int
    let demo: Bool

    var body: some View {
        Text((demo ? "DEMO – simulated data, not from a real vehicle. " : "") + caveat)
            .font(.system(size: 7.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Text("Generated \(generated.formatted(date: .abbreviated, time: .shortened))")
            Spacer()
            Text("Page \(number) of \(of)")
        }
        .font(.system(size: 8))
        .foregroundStyle(.secondary)
    }
}
