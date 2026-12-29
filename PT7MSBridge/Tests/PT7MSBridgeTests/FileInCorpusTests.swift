import XCTest
@testable import PT7MSBridge

/// Corpus regression test: the committed `data/file-in/` files must parse
/// into the records the Phase-7 cases expect (TC5). The repo path is
/// derived from `#filePath` so the test reads the real corpus files.
@MainActor
final class FileInCorpusTests: XCTestCase {

    private static func corpusURL(_ name: String) -> URL {
        // …/pt7ms-log-bridge/PT7MSBridge/Tests/PT7MSBridgeTests/FileInCorpusTests.swift
        let url = URL(fileURLWithPath: #filePath)
        let repo = url.deletingLastPathComponent()  // …/Tests/PT7MSBridgeTests
            .deletingLastPathComponent()            // …/Tests
            .deletingLastPathComponent()            // …/PT7MSBridge
            .deletingLastPathComponent()            // repo root
        return repo.appendingPathComponent("data/file-in/\(name)")
    }

    func testParseEncodingBomCrlf() throws {
        let url = Self.corpusURL("encoding-bom-crlf.adif")
        let text = try String(contentsOf: url, encoding: .utf8)
        let result = AdifFormatParser().parse(text)
        for record in result.records {
            print("CORPUS record call=\(record.call) band=\(record.band) "
                  + "station=\(record.rawFields["STATION_CALLSIGN"] ?? "nil") "
                  + "name=\(record.rawFields["NAME"] ?? "nil")")
        }
        XCTAssertEqual(result.records.count, 2, "BOM + CRLF + umlaut must yield both records")
        XCTAssertEqual(result.records[0].rawFields["STATION_CALLSIGN"], "PT7MS/M")
        XCTAssertEqual(result.records[1].rawFields["STATION_CALLSIGN"], "PT7MS/M",
                       "TEST7 must keep its STATION_CALLSIGN")
        XCTAssertEqual(result.records[0].rawFields["NAME"], "Müller")
    }

    func testParseEntityCall() throws {
        let url = Self.corpusURL("entity-call.adif")
        let text = try String(contentsOf: url, encoding: .utf8)
        let result = AdifFormatParser().parse(text)
        for record in result.records {
            print("CORPUS record call=\(record.call) station=\(record.rawFields["STATION_CALLSIGN"] ?? "nil")")
        }
        XCTAssertEqual(result.records.count, 2, "both entity records must parse (CALL:8 fix)")
        guard result.records.count == 2 else { return }
        XCTAssertEqual(result.records[0].call, "<script>")
        XCTAssertEqual(result.records[1].call, "&lt;script&gt;")
    }

    /// Bisect: realistic full records pinning the field-scan behavior the
    /// corpus run exposed (last-field truncation, multi-byte values, CRLF,
    /// comment poisoning).
    func testParseBisect() throws {
        let parser = AdifFormatParser()
        let record2 = "<QSO_DATE:8>20261226<TIME_ON:6>182500<CALL:13>&lt;script&gt;<BAND:3>20m<MODE:4>FT8<STATION_CALLSIGN:7>PT7MS/M<EOR>"
        let test7 = "<QSO_DATE:8>20261226<TIME_ON:6>185100<CALL:5>TEST7<BAND:3>40m<MODE:3>CW<STATION_CALLSIGN:7>PT7MS/M<EOR>"
        let test6 = "<QSO_DATE:8>20261226<TIME_ON:6>185000<CALL:5>TEST6<BAND:3>20m<MODE:4>FT8<NAME:7>Müller<STATION_CALLSIGN:7>PT7MS/M<EOR>"
        let cases: [(String, String)] = [
            ("record2 alone", record2),
            ("record2 + comments before", "%% comment with <script> inside\n" + record2),
            ("test7 alone LF", test7),
            ("test7 alone CRLF", test7 + "\r\n"),
            ("test6 alone", test6),
            ("test6+test7 CRLF", test6 + "\r\n" + test7 + "\r\n"),
            ("test6+test7 LF", test6 + "\n" + test7 + "\n"),
        ]
        for (label, text) in cases {
            let result = parser.parse(text)
            let calls = result.records.map { record in
                "\(record.call)(station:\(record.rawFields["STATION_CALLSIGN"] ?? "nil"),"
                    + "name:\(record.rawFields["NAME"] ?? "nil")) "
                    + "keys=\(record.rawFields.keys.sorted().joined(separator: ","))"
            }
            let raw = AdifFormatParser.rawRecordFields(in: text)
            let rawDesc = raw.map { dict in
                dict.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " | ")
            }
            print("CORPUS bisect [\(label)]: \(calls) skipped=\(result.malformedSkipped)")
            print("CORPUS rawscan [\(label)]: \(rawDesc) inputBytes=\(text.utf8.count)")
        }
    }
}