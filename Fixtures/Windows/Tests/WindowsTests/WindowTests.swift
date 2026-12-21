#if SWIFT_PACKAGE
import Testing
@testable import Windows

@Test func windowChecks() {
    checkWindows { passed, message in
        #expect(passed, Comment(rawValue: message))
    }
}
#else
import Darwin
@main enum VisibleTests {
    static func main() {
        var failures = 0
        checkWindows { passed, message in
            if !passed {
                print("FAIL", message)
                failures += 1
            }
        }
        if failures > 0 { exit(1) }
        print("All visible checks passed")
    }
}
#endif

func checkWindows(_ check: (Bool, String) -> Void) {
    check(Clock.minute(-1) == 1439, "Clock.minute(-1) should be 1439")
    let window = Window(start: 1320, end: 90)
    check(window.contains(1320), "1320 is included")
    check(window.contains(30), "30 is inside 1320..<90")
    check(!window.contains(90), "90 is excluded")
    check(!window.contains(600), "600 is outside 1320..<90")
    check(!Window(start: 42, end: 42).contains(42), "equal endpoints are empty")
}
