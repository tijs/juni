import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import juni

private final class PDFBundle {}

@Test func extractedPDFPageIsIsolatedAndCitable() async throws {
  let binary = Bundle(for: PDFBundle.self).bundleURL.deletingLastPathComponent()
    .appendingPathComponent("juni").path
  let buffer = NSMutableData()
  let consumer = try #require(CGDataConsumer(data: buffer))
  var rect = CGRect(x: 0, y: 0, width: 480, height: 480)
  let context = try #require(CGContext(consumer: consumer, mediaBox: &rect, nil))
  for text in ["Birch, initial quote", "Flooring excluded", ""] {
    context.beginPDFPage(nil)
    context.textPosition = CGPoint(x: 24, y: 240)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text))
    CTLineDraw(line, context)
    context.endPDFPage()
  }
  context.closePDF()
  let data = buffer as Data
  let extracted = try await PDFText.extract(data, page: 2, binary: binary)
  #expect(extracted.contains("Page 2 of 3"))
  #expect(extracted.contains("Flooring excluded"))
  #expect(!extracted.contains("Birch"))
  for number in [0, 3, 4] {
    await #expect(throws: Failure.self) {
      try await PDFText.extract(data, page: number, binary: binary)
    }
  }
  await #expect(throws: Failure.self) {
    try await PDFText.extract(Data("hello".utf8), page: 1, binary: binary)
  }
}
