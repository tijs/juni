import Foundation

/// Experimental benchmark intervention. The only signal is the visible test result.
struct FirstPassReview {
  private var delivered = false

  mutating func reminder(tool: String, result: Object) -> String? {
    guard !delivered, tool == "run_tests", result["passed"] as? Bool == true,
      result["error"] == nil
    else { return nil }
    delivered = true
    return """
      Before finishing, compare the implementation against each requirement in the original task. Check one case the visible tests might miss. If you find a discrepancy, fix it and rerun the tests.
      """
  }
}
