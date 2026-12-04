#if os(macOS)
import Foundation

/// WebCore's platform data cues contain string fields and a scalar or binary payload.
/// Write the same structured-clone format consumed by the browser's message ports.
@objc(WebJavaSwiftCoreMediaMetadata)
public final class WebKitMediaMetadata: NSObject {
    @objc(wireBytesForDictionary:)
    public static func wireBytes(for dictionary: NSDictionary) -> Data? {
        var encoder = Encoder()
        for case let key as NSString in dictionary.keyEnumerator() {
            guard let value = dictionary.object(forKey: key) else { continue }
            guard encoder.property(key, value) else { return nil }
        }
        encoder.integer(UInt32.max) // End of the object's own properties.
        return encoder.bytes
    }

    private struct Encoder {
        // StructuredCloneTags.h, version 15, followed by ObjectTag.
        private enum Tag: UInt8 {
            case object = 2, booleanFalse = 8, booleanTrue = 9, double = 10
            case string = 16, emptyString = 17, arrayBuffer = 21
        }

        var bytes = Data([15, 0, 0, 0, Tag.object.rawValue])

        private mutating func tag(_ tag: Tag) { bytes.append(tag.rawValue) }

        mutating func integer<T: FixedWidthInteger & UnsignedInteger>(_ value: T) {
            for shift in stride(from: 0, to: T.bitWidth, by: 8) {
                bytes.append(UInt8(truncatingIfNeeded: value >> shift))
            }
        }

        mutating func string(_ value: NSString) -> Bool {
            // The high bit selects the Latin-1 encoding in a wire string.
            guard value.length <= Int(Int32.max) else { return false }
            integer(UInt32(value.length))
            for index in 0..<value.length { integer(value.character(at: index)) }
            return true
        }

        mutating func property(_ key: NSString, _ value: Any) -> Bool {
            // NSDate payloads, though valid AVMetadataItem values, have never
            // been exposed by WebCore's macOS data cue binding.
            let text: NSString?
            if let locale = value as? NSLocale { text = locale.localeIdentifier as NSString }
            else { text = value as? NSString }
            if let text {
                guard string(key) else { return false }
                tag(text.length == 0 ? .emptyString : .string)
                return text.length == 0 || string(text)
            }
            if let number = value as? NSNumber {
                guard string(key) else { return false }
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    tag(number.boolValue ? .booleanTrue : .booleanFalse)
                } else {
                    tag(.double)
                    integer(number.doubleValue.bitPattern)
                }
            } else if let data = value as? Data {
                guard string(key) else { return false }
                tag(.arrayBuffer)
                integer(UInt64(data.count))
                bytes.append(data)
            }
            return true
        }
    }
}
#endif
