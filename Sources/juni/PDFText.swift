import Foundation
import PDFKit

enum PDFText {
  static let limit = 16 * 1024 * 1024
  static func extract(
    _ data: Data, page: Int,
    binary: String = Bundle.main.executableURL!.resolvingSymlinksInPath().path
  ) async throws -> String {
    guard !data.isEmpty, data.count <= limit, (1...10000).contains(page) else {
      throw Failure("Use a PDF up to 16 MiB and a page number from 1 to 10000.")
    }
    let bytes = try await ToolProcess.run(
      "/usr/bin/sandbox-exec",
      LocalCompute.sandbox(binary) + ["--pdf-worker", String(page)], input: data,
      limit: ProjectFiles.textLimit, seconds: 8, memoryLimit: 384 * 1024 * 1024)
    guard let output = String(data: bytes, encoding: .utf8), output.hasPrefix("Page ") else {
      throw Failure(String(data: bytes, encoding: .utf8) ?? "Could not read the PDF page.")
    }
    return output
  }

  // Parse only the supplied bytes, in a separate process with no project access.
  static func worker(_ number: Int) throws -> String {
    guard let bytes = try FileHandle.standardInput.readToEnd(), bytes.count <= limit,
      let pdf = PDFDocument(data: bytes)
    else { throw Failure("Invalid PDF.") }
    guard !pdf.isLocked, pdf.allowsCopying else { throw Failure("PDF text is protected.") }
    guard number > 0, number <= pdf.pageCount, let page = pdf.page(at: number - 1) else {
      throw Failure("Requested page outside this PDF (\(pdf.pageCount) pages).")
    }
    guard let text = page.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw Failure("No selectable text on this page. OCR is unavailable.")
    }
    let result = "Page \(number) of \(pdf.pageCount)\n" + text
    guard result.utf8.count <= ProjectFiles.textLimit else {
      throw Failure("PDF page exceeds text limit.")
    }
    return result
  }
}
