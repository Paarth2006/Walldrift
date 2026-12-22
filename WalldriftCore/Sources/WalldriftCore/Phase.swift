/// The four parts of a day, in order.
public enum Phase: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable, Identifiable {
    case morning, day, evening, night

    public var id: String { rawValue }
    public var name: String { rawValue.capitalized }
}
