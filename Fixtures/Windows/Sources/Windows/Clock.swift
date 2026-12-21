enum Clock {
    // Convert an absolute offset to a minute in the repeating day.
    static func minute(_ offset: Int) -> Int {
        offset % 1440
    }
}
