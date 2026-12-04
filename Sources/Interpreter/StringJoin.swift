// Array joins can represent millions of adjacent holes or zero-filled elements.
// Check the logical UTF-16 length before constructing the repeated rope.
struct StringJoin {
    let separator: Units
    private(set) var text = Units()
    private var started = false

    init(separator: Units) { self.separator = separator }

    mutating func append(_ element: Units, copies: Int = 1, in realm: JavaScriptRealm) throws {
        guard copies > 0 else { return }
        var remaining = copies
        let limit = Int(Int32.max)
        if !started {
            guard element.count <= limit else { throw realm.rangeError("Out of memory") }
            text = element
            started = true
            remaining -= 1
        }
        guard remaining > 0 else { return }
        let width = separator.count + element.count
        guard width > 0 else { return }
        guard remaining <= (limit-text.count)/width else { throw realm.rangeError("Out of memory") }
        if remaining == 1 {
            text += separator
            text += element
        } else {
            text += (separator + element).repeated(to:remaining*width)
        }
    }
}
