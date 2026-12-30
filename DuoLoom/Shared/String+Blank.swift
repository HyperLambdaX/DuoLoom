extension String {
    /// Empty or whitespace only.
    nonisolated var isBlank: Bool {
        allSatisfy(\.isWhitespace)
    }
}
