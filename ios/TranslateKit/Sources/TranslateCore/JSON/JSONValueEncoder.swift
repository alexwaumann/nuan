import Foundation

extension JSONValue {
    /// Encodes any `Encodable` into a `JSONValue`, keeping keys in the order they are encoded
    /// (declaration order for synthesized `Codable`). `encodeIfPresent(nil)` omits the key, as
    /// JavaScript omits `undefined`; `encodeNil` writes `null`. Non-finite numbers become `null`.
    public init(encoding value: some Encodable) throws {
        if let v = value as? JSONValue {
            self = v
            return
        }
        let slot = Slot()
        try value.encode(to: ValueEncoder(slot: slot, codingPath: []))
        self = slot.resolve()
    }
}

extension Encodable {
    /// `JSON.stringify(self, null, indent)` with keys in encoding order.
    public func jsonString(indent: Int = 0) throws -> String {
        try JSONValue(encoding: self).stringify(indent: indent)
    }
}

// MARK: - Implementation

private final class Slot {
    enum Content {
        case empty
        case value(JSONValue)
        case object(ObjectBox)
        case array(ArrayBox)
    }

    var content: Content = .empty

    func resolve() -> JSONValue {
        switch content {
        case .empty: return .object(JSONObject())
        case .value(let v): return v
        case .object(let o):
            var obj = JSONObject()
            for k in o.keys { obj[k] = o.slots[k]!.resolve() }
            return .object(obj)
        case .array(let a): return .array(a.slots.map { $0.resolve() })
        }
    }

    func objectBox() -> ObjectBox {
        if case .object(let o) = content { return o }
        let o = ObjectBox()
        content = .object(o)
        return o
    }

    func arrayBox() -> ArrayBox {
        if case .array(let a) = content { return a }
        let a = ArrayBox()
        content = .array(a)
        return a
    }
}

private final class ObjectBox {
    var keys: [String] = []
    var slots: [String: Slot] = [:]

    func slot(_ key: String) -> Slot {
        if let s = slots[key] { return s }
        let s = Slot()
        keys.append(key)
        slots[key] = s
        return s
    }
}

private final class ArrayBox {
    var slots: [Slot] = []

    func append() -> Slot {
        let s = Slot()
        slots.append(s)
        return s
    }
}

private func encodeValue(_ value: some Encodable, into slot: Slot, codingPath: [any CodingKey]) throws {
    if let v = value as? JSONValue {
        slot.content = .value(v)
        return
    }
    try value.encode(to: ValueEncoder(slot: slot, codingPath: codingPath))
}

private func number(_ d: Double) -> JSONValue { d.isFinite ? .number(d) : .null }

private struct ValueEncoder: Encoder {
    let slot: Slot
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        KeyedEncodingContainer(KeyedContainer<Key>(box: slot.objectBox(), codingPath: codingPath))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        UnkeyedContainer(box: slot.arrayBox(), codingPath: codingPath)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        SingleContainer(slot: slot, codingPath: codingPath)
    }
}

private struct KeyedContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let box: ObjectBox
    let codingPath: [any CodingKey]

    func set(_ v: JSONValue, _ key: Key) { box.slot(key.stringValue).content = .value(v) }

    mutating func encodeNil(forKey key: Key) throws { set(.null, key) }
    mutating func encode(_ value: Bool, forKey key: Key) throws { set(.bool(value), key) }
    mutating func encode(_ value: String, forKey key: Key) throws { set(.string(value), key) }
    mutating func encode(_ value: Double, forKey key: Key) throws { set(number(value), key) }
    mutating func encode(_ value: Float, forKey key: Key) throws { set(number(Double(value)), key) }
    mutating func encode(_ value: Int, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: Int8, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: Int16, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: Int32, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: Int64, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: UInt, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: UInt8, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: UInt16, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: UInt32, forKey key: Key) throws { set(.number(Double(value)), key) }
    mutating func encode(_ value: UInt64, forKey key: Key) throws { set(.number(Double(value)), key) }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        try encodeValue(value, into: box.slot(key.stringValue), codingPath: codingPath + [key])
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type, forKey key: Key)
        -> KeyedEncodingContainer<NestedKey>
    {
        KeyedEncodingContainer(KeyedContainer<NestedKey>(box: box.slot(key.stringValue).objectBox(), codingPath: codingPath + [key]))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        UnkeyedContainer(box: box.slot(key.stringValue).arrayBox(), codingPath: codingPath + [key])
    }

    mutating func superEncoder() -> any Encoder {
        ValueEncoder(slot: box.slot("super"), codingPath: codingPath)
    }

    mutating func superEncoder(forKey key: Key) -> any Encoder {
        ValueEncoder(slot: box.slot(key.stringValue), codingPath: codingPath + [key])
    }
}

private struct UnkeyedContainer: UnkeyedEncodingContainer {
    let box: ArrayBox
    let codingPath: [any CodingKey]
    var count: Int { box.slots.count }

    func add(_ v: JSONValue) { box.append().content = .value(v) }

    mutating func encodeNil() throws { add(.null) }
    mutating func encode(_ value: Bool) throws { add(.bool(value)) }
    mutating func encode(_ value: String) throws { add(.string(value)) }
    mutating func encode(_ value: Double) throws { add(number(value)) }
    mutating func encode(_ value: Float) throws { add(number(Double(value))) }
    mutating func encode(_ value: Int) throws { add(.number(Double(value))) }
    mutating func encode(_ value: Int8) throws { add(.number(Double(value))) }
    mutating func encode(_ value: Int16) throws { add(.number(Double(value))) }
    mutating func encode(_ value: Int32) throws { add(.number(Double(value))) }
    mutating func encode(_ value: Int64) throws { add(.number(Double(value))) }
    mutating func encode(_ value: UInt) throws { add(.number(Double(value))) }
    mutating func encode(_ value: UInt8) throws { add(.number(Double(value))) }
    mutating func encode(_ value: UInt16) throws { add(.number(Double(value))) }
    mutating func encode(_ value: UInt32) throws { add(.number(Double(value))) }
    mutating func encode(_ value: UInt64) throws { add(.number(Double(value))) }

    mutating func encode<T: Encodable>(_ value: T) throws {
        try encodeValue(value, into: box.append(), codingPath: codingPath + [AnyCodingKey(intValue: count)!])
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        KeyedEncodingContainer(KeyedContainer<NestedKey>(box: box.append().objectBox(), codingPath: codingPath))
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        UnkeyedContainer(box: box.append().arrayBox(), codingPath: codingPath)
    }

    mutating func superEncoder() -> any Encoder {
        ValueEncoder(slot: box.append(), codingPath: codingPath)
    }
}

private struct SingleContainer: SingleValueEncodingContainer {
    let slot: Slot
    let codingPath: [any CodingKey]

    func set(_ v: JSONValue) { slot.content = .value(v) }

    mutating func encodeNil() throws { set(.null) }
    mutating func encode(_ value: Bool) throws { set(.bool(value)) }
    mutating func encode(_ value: String) throws { set(.string(value)) }
    mutating func encode(_ value: Double) throws { set(number(value)) }
    mutating func encode(_ value: Float) throws { set(number(Double(value))) }
    mutating func encode(_ value: Int) throws { set(.number(Double(value))) }
    mutating func encode(_ value: Int8) throws { set(.number(Double(value))) }
    mutating func encode(_ value: Int16) throws { set(.number(Double(value))) }
    mutating func encode(_ value: Int32) throws { set(.number(Double(value))) }
    mutating func encode(_ value: Int64) throws { set(.number(Double(value))) }
    mutating func encode(_ value: UInt) throws { set(.number(Double(value))) }
    mutating func encode(_ value: UInt8) throws { set(.number(Double(value))) }
    mutating func encode(_ value: UInt16) throws { set(.number(Double(value))) }
    mutating func encode(_ value: UInt32) throws { set(.number(Double(value))) }
    mutating func encode(_ value: UInt64) throws { set(.number(Double(value))) }

    mutating func encode<T: Encodable>(_ value: T) throws {
        try encodeValue(value, into: slot, codingPath: codingPath)
    }
}
