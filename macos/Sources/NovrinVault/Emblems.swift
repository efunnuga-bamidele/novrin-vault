import NovrinUI
import SwiftUI
import VaultCore

extension Emblem {
    /// The app itself: the door of a vault with its bolts and a keyhole, clear at 16 pixels too.
    static let app = Emblem(light: 0xBFE6FF, middle: 0x2A6FD0, dark: 0x122E7C, body: square, marks: [
        .init("M120 58a62 62 0 1 0 .1 0Z", stroke: 15), .init("M120 90a20 20 0 0 1 10 37.3l7 26.7h-34l7-26.7a20 20 0 0 1 10-37.3Z"),
        .init("M48 92v56M192 92v56", stroke: 11, opacity: 0.75),
    ])
    static let everything = Emblem(light: 0xBFE6FF, middle: 0x2A7FDC, dark: 0x123C8F, body: folded, marks: [.init("M74 92h50M74 122h92M74 152h92", stroke: 13)])
    static let favourites = Emblem(light: 0xFFC4DE, middle: 0xC0286F, dark: 0x5A0B36, body: circle, marks: [.init("M120 66l16 34 37 5-27 26 7 37-33-18-33 18 7-37-27-26 37-5Z")])
    static let soon = Emblem(light: 0xFFE3A5, middle: 0xD9711D, dark: 0x5C200B, body: circle, marks: [.init("M120 70a48 48 0 1 0 .1 0Z", stroke: 12), .init("M120 92v28l20 14", stroke: 12)])
    static let deleted = Emblem(light: 0xDCCBFF, middle: 0x6A3FE6, dark: 0x25107A, body: square, marks: [.init("M72 88h96M100 88V72h40v16", stroke: 12), .init("M84 104l6 66h60l6-66", stroke: 12)])
}
extension Section {
    var emblem: Emblem { switch self { case .all: .everything; case .favourites: .favourites; case .soon: .soon; case .deleted: .deleted; case .settings: .settings } }
    var palette: Palette { switch self { case .all: .blue; case .favourites: .pink; case .soon: .orange; case .deleted: .violet; case .settings: .indigo } }
}
extension Kind {
    var icon: String { switch self { case .passport: "globe"; case .id: "person.text.rectangle"; case .contract: "signature"; case .certificate: "rosette"; case .insurance: "umbrella"; case .codes: "number.square"; case .note: "note.text"; case .document: "doc" } }
}
