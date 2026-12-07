/// Swift's default description of a struct, with the named fields shown as `[REDACTED]` when they hold a value.
/// Fails closed: if field names aren't available, every value is hidden.
func redactedDescription(of value: Any, hiding hidden: Set<String>) -> String {
    let fields = Mirror(reflecting: value).children.map { child -> String in
        // Builds that strip reflection names give no labels, so hide any field that can't be identified.
        guard let label = child.label else { return "_: [REDACTED]" }
        let shown = hidden.contains(label) && !isNil(child.value) ? "[REDACTED]" : String(reflecting: child.value)
        return "\(label): \(shown)"
    }
    return "\(type(of: value))(\(fields.joined(separator: ", ")))"
}

private func isNil(_ value: Any) -> Bool {
    let mirror = Mirror(reflecting: value)
    return mirror.displayStyle == .optional && mirror.children.isEmpty
}
