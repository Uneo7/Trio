import Foundation
import PumpHostKit
import Testing

@testable import Trio

@Suite("TesseraSessionLinkFormat") struct TesseraSessionLinkFormatTests {
    private let format = TesseraSessionLinkFormat(scheme: "trio")

    private func link(_ text: String) throws -> URL {
        try #require(URL(string: text))
    }

    private func encoded(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    @Test("A link of this version carries its blob") func readsVersionOne() throws {
        let blob: [UInt8] = [0xAB, 0xCD, 0xEF, 0x01, 0x02]
        let url = try link("trio://pump-session?v=1&d=\(encoded(blob))")
        #expect(format.looksLikeOne(url))
        #expect(try format.blob(from: url) == Data(blob))
    }

    @Test("Another scheme is not ours") func refusesOtherScheme() throws {
        let url = try link("pendora://pump-session?v=1&d=\(encoded([1, 2, 3]))")
        #expect(!format.looksLikeOne(url))
        #expect(throws: SessionTransferError.notASessionLink) { try format.blob(from: url) }
    }

    @Test("Another host is not ours") func refusesOtherHost() throws {
        let url = try link("trio://device-select-resp?v=1&d=\(encoded([1, 2, 3]))")
        #expect(!format.looksLikeOne(url))
        #expect(throws: SessionTransferError.notASessionLink) { try format.blob(from: url) }
    }

    @Test("A build with another scheme reads its own links") func readsForkScheme() throws {
        let fork = TesseraSessionLinkFormat(scheme: "triodev")
        let url = try link("triodev://pump-session?v=1&d=\(encoded([7]))")
        #expect(try fork.blob(from: url) == Data([7]))
    }

    @Test("A version this build does not read is refused") func refusesOtherVersion() throws {
        let url = try link("trio://pump-session?v=2&d=\(encoded([1]))")
        #expect(throws: SessionTransferError.unsupportedFormat("2")) { try format.blob(from: url) }
    }

    @Test("A link with no version is refused") func refusesMissingVersion() throws {
        let url = try link("trio://pump-session?d=\(encoded([1]))")
        #expect(throws: SessionTransferError.unsupportedFormat("(none)")) { try format.blob(from: url) }
    }

    @Test("A parameter this version does not define is refused") func refusesExtraParameter() throws {
        let url = try link("trio://pump-session?v=1&d=\(encoded([1]))&x=2")
        #expect(throws: SessionTransferError.unexpectedParameter("x")) { try format.blob(from: url) }
    }

    @Test("A repeated parameter is refused") func refusesRepeatedParameter() throws {
        let url = try link("trio://pump-session?v=1&v=1&d=\(encoded([1]))")
        #expect(throws: SessionTransferError.unexpectedParameter("v")) { try format.blob(from: url) }
    }

    @Test("A link with no payload is refused") func refusesEmptyPayload() throws {
        let url = try link("trio://pump-session?v=1&d=")
        #expect(throws: SessionTransferError.missingPayload) { try format.blob(from: url) }
    }

    @Test("Standard base64 is not base64url") func refusesStandardAlphabet() throws {
        let url = try link("trio://pump-session?v=1&d=%2B%2F%2B%2F")
        #expect(throws: SessionTransferError.malformedPayload) { try format.blob(from: url) }
    }

    @Test("A payload over the limit is refused before it is decoded") func refusesLargePayload() throws {
        let big = String(repeating: "A", count: TesseraSessionLinkFormat.maxLinkBytes)
        let url = try link("trio://pump-session?v=1&d=\(big)")
        #expect(throws: SessionTransferError.self) { try format.blob(from: url) }
    }

    @Test("A file is the blob itself") func readsFile() throws {
        #expect(try format.blob(fromFileContents: Data([1, 2, 3])) == Data([1, 2, 3]))
    }

    @Test("An empty file carries no pairing") func refusesEmptyFile() {
        #expect(throws: SessionTransferError.missingPayload) { try format.blob(fromFileContents: Data()) }
    }

    @Test("A file over the limit is refused") func refusesLargeFile() {
        let contents = Data(repeating: 0, count: TesseraSessionLinkFormat.maxBlobBytes + 1)
        #expect(throws: SessionTransferError.tooLarge(bytes: contents.count)) {
            try format.blob(fromFileContents: contents)
        }
    }

    // MARK: - The scheme this build answers to

    private func urlTypes(_ schemes: [[String]]) -> [[String: Any]] {
        schemes.map { ["CFBundleURLSchemes": $0] }
    }

    @Test("The app's scheme is the one that is not the other tool's") func picksAppScheme() {
        let found = TesseraSessionLinkFormat.appScheme(
            excluding: ["pendora"],
            urlTypes: urlTypes([["pendora"], ["triodev"]])
        )
        #expect(found == "triodev")
    }

    @Test("No kit's scheme is taken, however many kits there are") func picksPastEveryKit() {
        let found = TesseraSessionLinkFormat.appScheme(
            excluding: ["pendora", "otherkit"],
            urlTypes: urlTypes([["pendora"], ["otherkit"], ["triodev"]])
        )
        #expect(found == "triodev")
    }

    @Test("With no scheme of our own the app keeps its name") func fallsBackToTrio() {
        #expect(TesseraSessionLinkFormat.appScheme(
            excluding: ["pendora"],
            urlTypes: urlTypes([["pendora"]])
        ) == "trio")
        #expect(TesseraSessionLinkFormat.appScheme(excluding: ["pendora"], urlTypes: nil) == "trio")
    }

    @Test("This build reads the links of the scheme it declares") func readsBundleScheme() throws {
        let scheme = TesseraSessionLinkFormat.appScheme(excluding: ["pendora"])
        let built = TesseraSessionLinkFormat(scheme: scheme)
        let url = try link("\(scheme)://pump-session?v=1&d=\(encoded([9]))")
        #expect(try built.blob(from: url) == Data([9]))
    }
}
