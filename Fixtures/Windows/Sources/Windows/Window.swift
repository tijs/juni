struct Window {
    let start: Int
    let end: Int

    // The start is included, the end is excluded.
    func contains(_ offset: Int) -> Bool {
        let minute = Clock.minute(offset)
        return minute >= start && minute < end
    }
}
