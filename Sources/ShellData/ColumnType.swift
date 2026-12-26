import CDuckDB
import Foundation
import ShellCore

/// A column's type, read once per result, and how to turn its values into JSON without losing anything:
/// numbers that a Double can't hold exactly, and all dates and times, become text.
struct ColumnType {
    private enum Kind {
        case plain
        case decimal(storage: duckdb_type, scale: Int)
        case choice(storage: duckdb_type, names: [String])
        indirect case list(ColumnType)
        indirect case array(ColumnType, count: Int)
        indirect case map(key: ColumnType, value: ColumnType)
        case fields([(name: String, type: ColumnType)])
        case union([ColumnType])
    }
    private let id: duckdb_type
    private let kind: Kind
    /// As DuckDB writes it: `DECIMAL(18,2)`, `BIGINT[]`.
    let name: String

    init(_ type: duckdb_logical_type?) {
        func child(_ type: duckdb_logical_type?) -> ColumnType {
            var type = type
            defer { duckdb_destroy_logical_type(&type) }
            return ColumnType(type)
        }
        id = duckdb_get_type_id(type)
        let alias = take(duckdb_logical_type_get_alias(type))
        switch id {
        case DUCKDB_TYPE_DECIMAL:
            let scale = Int(duckdb_decimal_scale(type))
            kind = .decimal(storage: duckdb_decimal_internal_type(type), scale: scale)
            name = "DECIMAL(\(duckdb_decimal_width(type)),\(scale))"
        case DUCKDB_TYPE_ENUM:
            kind = .choice(storage: duckdb_enum_internal_type(type),
                           names: (0..<idx_t(duckdb_enum_dictionary_size(type))).map { take(duckdb_enum_dictionary_value(type, $0)) ?? "" })
            name = alias ?? "ENUM"
        case DUCKDB_TYPE_LIST:
            let element = child(duckdb_list_type_child_type(type))
            kind = .list(element); name = element.name + "[]"
        case DUCKDB_TYPE_ARRAY:
            let element = child(duckdb_array_type_child_type(type)), count = Int(duckdb_array_type_array_size(type))
            kind = .array(element, count: count); name = "\(element.name)[\(count)]"
        case DUCKDB_TYPE_MAP:
            let key = child(duckdb_map_type_key_type(type)), value = child(duckdb_map_type_value_type(type))
            kind = .map(key: key, value: value); name = "MAP(\(key.name), \(value.name))"
        case DUCKDB_TYPE_STRUCT:
            let fields = (0..<duckdb_struct_type_child_count(type)).map {
                (name: take(duckdb_struct_type_child_name(type, $0)) ?? "", type: child(duckdb_struct_type_child_type(type, $0)))
            }
            kind = .fields(fields); name = "STRUCT(\(fields.map { "\($0.name) \($0.type.name)" }.joined(separator: ", ")))"
        case DUCKDB_TYPE_UNION:
            let members = (0..<duckdb_union_type_member_count(type)).map { child(duckdb_union_type_member_type(type, $0)) }
            kind = .union(members); name = "UNION"
        default:
            kind = .plain
            name = alias ?? Self.names[id.rawValue] ?? "UNKNOWN"
        }
    }

    private static let names: [UInt32: String] = Dictionary(uniqueKeysWithValues: [
        (DUCKDB_TYPE_BOOLEAN, "BOOLEAN"), (DUCKDB_TYPE_TINYINT, "TINYINT"), (DUCKDB_TYPE_SMALLINT, "SMALLINT"), (DUCKDB_TYPE_INTEGER, "INTEGER"),
        (DUCKDB_TYPE_BIGINT, "BIGINT"), (DUCKDB_TYPE_HUGEINT, "HUGEINT"), (DUCKDB_TYPE_UTINYINT, "UTINYINT"), (DUCKDB_TYPE_USMALLINT, "USMALLINT"),
        (DUCKDB_TYPE_UINTEGER, "UINTEGER"), (DUCKDB_TYPE_UBIGINT, "UBIGINT"), (DUCKDB_TYPE_UHUGEINT, "UHUGEINT"), (DUCKDB_TYPE_FLOAT, "FLOAT"),
        (DUCKDB_TYPE_DOUBLE, "DOUBLE"), (DUCKDB_TYPE_VARCHAR, "VARCHAR"), (DUCKDB_TYPE_BLOB, "BLOB"), (DUCKDB_TYPE_BIT, "BIT"), (DUCKDB_TYPE_UUID, "UUID"),
        (DUCKDB_TYPE_DATE, "DATE"), (DUCKDB_TYPE_TIME, "TIME"), (DUCKDB_TYPE_TIME_NS, "TIME_NS"), (DUCKDB_TYPE_TIME_TZ, "TIME WITH TIME ZONE"),
        (DUCKDB_TYPE_TIMESTAMP, "TIMESTAMP"), (DUCKDB_TYPE_TIMESTAMP_S, "TIMESTAMP_S"), (DUCKDB_TYPE_TIMESTAMP_MS, "TIMESTAMP_MS"),
        (DUCKDB_TYPE_TIMESTAMP_NS, "TIMESTAMP_NS"), (DUCKDB_TYPE_TIMESTAMP_TZ, "TIMESTAMP WITH TIME ZONE"),
        (DUCKDB_TYPE_TIMESTAMP_TZ_NS, "TIMESTAMP_NS WITH TIME ZONE"), (DUCKDB_TYPE_INTERVAL, "INTERVAL"), (DUCKDB_TYPE_SQLNULL, "NULL"),
        (DUCKDB_TYPE_BIGNUM, "BIGNUM"), (DUCKDB_TYPE_GEOMETRY, "GEOMETRY"), (DUCKDB_TYPE_VARIANT, "VARIANT"),
    ].map { ($0.0.rawValue, $0.1) })

    /// The C API gives no way to read the rest.
    var isReadable: Bool {
        switch kind {
        case .plain: Self.names[id.rawValue] != nil && ![DUCKDB_TYPE_BIGNUM, DUCKDB_TYPE_GEOMETRY, DUCKDB_TYPE_VARIANT].contains(id)
        case .decimal, .choice: true
        case .list(let element), .array(let element, _): element.isReadable
        case .map(let key, let value): key.isReadable && value.isReadable
        case .fields(let fields): fields.allSatisfy(\.type.isReadable)
        case .union(let members): members.allSatisfy(\.isReadable)
        }
    }

    /// A value for a table cell: lists and structs become JSON text.
    func cell(_ vector: duckdb_vector?, _ row: Int) -> JSONValue {
        switch value(vector, row) {
        case let nested where nested.arrayValue != nil || nested.objectValue != nil: .string(nested.canonicalText)
        case let scalar: scalar
        }
    }

    private func value(_ vector: duckdb_vector?, _ row: Int) -> JSONValue {
        if let validity = duckdb_vector_get_validity(vector), !duckdb_validity_row_is_valid(validity, idx_t(row)) { return .null }
        func load<T>(_: T.Type) -> T { duckdb_vector_get_data(vector)!.assumingMemoryBound(to: T.self)[row] }
        switch kind {
        case .plain:
            return plain(vector, row)
        case .decimal(let storage, let scale):
            let digits = switch storage {
            case DUCKDB_TYPE_SMALLINT: Int128(load(Int16.self))
            case DUCKDB_TYPE_INTEGER: Int128(load(Int32.self))
            case DUCKDB_TYPE_BIGINT: Int128(load(Int64.self))
            default: Int128(load(duckdb_hugeint.self))
            }
            return Self.decimal(digits, scale: scale)
        case .choice(let storage, let names):
            let index = switch storage {
            case DUCKDB_TYPE_UTINYINT: Int(load(UInt8.self))
            case DUCKDB_TYPE_USMALLINT: Int(load(UInt16.self))
            default: Int(load(UInt32.self))
            }
            return .string(names[index])
        case .list(let element):
            let entry = load(duckdb_list_entry.self), items = duckdb_list_vector_get_child(vector)
            return .array((0..<Int(entry.length)).map { element.value(items, Int(entry.offset) + $0) })
        case .array(let element, let count):
            let items = duckdb_array_vector_get_child(vector)
            return .array((0..<count).map { element.value(items, row * count + $0) })
        case .map(let key, let value):
            let entry = load(duckdb_list_entry.self), pairs = duckdb_list_vector_get_child(vector)
            let keys = duckdb_struct_vector_get_child(pairs, 0), values = duckdb_struct_vector_get_child(pairs, 1)
            return .object(Dictionary((0..<Int(entry.length)).map { offset in
                let index = Int(entry.offset) + offset, name = key.value(keys, index)
                return (name.stringValue ?? name.canonicalText, value.value(values, index))
            }, uniquingKeysWith: { $1 }))
        case .fields(let fields):
            return .object(Dictionary(fields.enumerated().map { index, field in
                (field.name, field.type.value(duckdb_struct_vector_get_child(vector, idx_t(index)), row))
            }, uniquingKeysWith: { $1 }))
        case .union(let members):
            let tag = Int(duckdb_vector_get_data(duckdb_struct_vector_get_child(vector, 0))!.assumingMemoryBound(to: UInt8.self)[row])
            return members[tag].value(duckdb_struct_vector_get_child(vector, idx_t(tag + 1)), row)
        }
    }

    private func plain(_ vector: duckdb_vector?, _ row: Int) -> JSONValue {
        func load<T>(_: T.Type) -> T { duckdb_vector_get_data(vector)!.assumingMemoryBound(to: T.self)[row] }
        /// DuckDB's own text for a value, so every date and time prints the way its docs say.
        func text(_ value: duckdb_value?) -> String {
            var value = value
            defer { duckdb_destroy_value(&value) }
            return take(duckdb_get_varchar(value)) ?? ""
        }
        func moment(_ value: duckdb_value?, zone: String = "") -> JSONValue {
            let written = text(value)
            // "2026-01-02 03:04:05" becomes ISO 8601. Years BC and infinity have no such form.
            guard written.first?.isNumber == true, !written.contains("(BC)") else { return .string(written) }
            return .string(written.replacingOccurrences(of: " ", with: "T") + zone)
        }
        func number(_ value: Double) -> JSONValue { value.isFinite ? .number(value) : .string(value.isNaN ? "NaN" : value < 0 ? "-Infinity" : "Infinity") }

        switch id {
        case DUCKDB_TYPE_BOOLEAN: return .bool(load(Bool.self))
        case DUCKDB_TYPE_TINYINT: return Self.integer(load(Int8.self))
        case DUCKDB_TYPE_SMALLINT: return Self.integer(load(Int16.self))
        case DUCKDB_TYPE_INTEGER: return Self.integer(load(Int32.self))
        case DUCKDB_TYPE_BIGINT: return Self.integer(load(Int64.self))
        case DUCKDB_TYPE_UTINYINT: return Self.integer(load(UInt8.self))
        case DUCKDB_TYPE_USMALLINT: return Self.integer(load(UInt16.self))
        case DUCKDB_TYPE_UINTEGER: return Self.integer(load(UInt32.self))
        case DUCKDB_TYPE_UBIGINT: return Self.integer(load(UInt64.self))
        case DUCKDB_TYPE_HUGEINT: return Self.integer(Int128(load(duckdb_hugeint.self)))
        case DUCKDB_TYPE_UHUGEINT:
            let parts = load(duckdb_uhugeint.self)
            return Self.integer(UInt128(parts.upper) << 64 | UInt128(parts.lower))
        // Through text, so 0.1 stored as FLOAT reads 0.1 and not 0.10000000149.
        case DUCKDB_TYPE_FLOAT: return number(Double(load(Float.self).description) ?? .nan)
        case DUCKDB_TYPE_DOUBLE: return number(load(Double.self))
        case DUCKDB_TYPE_VARCHAR: return withBytes(vector, row) { .string(String(decoding: $0, as: UTF8.self)) }
        case DUCKDB_TYPE_BLOB: return withBytes(vector, row) { .string(text(duckdb_create_blob($0.baseAddress, idx_t($0.count)))) }
        case DUCKDB_TYPE_BIT:
            return withBytes(vector, row) { bytes in
                .string(text(duckdb_create_bit(duckdb_bit(data: UnsafeMutablePointer(mutating: bytes.baseAddress), size: idx_t(bytes.count)))))
            }
        case DUCKDB_TYPE_UUID:
            // Stored with the top bit flipped, so that it sorts as a signed number.
            let parts = load(duckdb_hugeint.self)
            return .string(text(duckdb_create_uuid(duckdb_uhugeint(lower: parts.lower, upper: UInt64(bitPattern: parts.upper) ^ (1 << 63)))))
        case DUCKDB_TYPE_DATE: return .string(text(duckdb_create_date(load(duckdb_date.self))))
        case DUCKDB_TYPE_TIME: return .string(text(duckdb_create_time(load(duckdb_time.self))))
        case DUCKDB_TYPE_TIME_NS: return .string(text(duckdb_create_time_ns(load(duckdb_time_ns.self))))
        case DUCKDB_TYPE_TIME_TZ: return .string(text(duckdb_create_time_tz_value(load(duckdb_time_tz.self))))
        case DUCKDB_TYPE_TIMESTAMP: return moment(duckdb_create_timestamp(load(duckdb_timestamp.self)))
        case DUCKDB_TYPE_TIMESTAMP_S: return moment(duckdb_create_timestamp_s(load(duckdb_timestamp_s.self)))
        case DUCKDB_TYPE_TIMESTAMP_MS: return moment(duckdb_create_timestamp_ms(load(duckdb_timestamp_ms.self)))
        case DUCKDB_TYPE_TIMESTAMP_NS: return moment(duckdb_create_timestamp_ns(load(duckdb_timestamp_ns.self)))
        // Stored in UTC.
        case DUCKDB_TYPE_TIMESTAMP_TZ: return moment(duckdb_create_timestamp(load(duckdb_timestamp.self)), zone: "Z")
        case DUCKDB_TYPE_TIMESTAMP_TZ_NS: return moment(duckdb_create_timestamp_ns(load(duckdb_timestamp_ns.self)), zone: "Z")
        case DUCKDB_TYPE_INTERVAL: return .string(text(duckdb_create_interval(load(duckdb_interval.self))))
        default: return .null
        }
    }

    /// Up to 12 bytes sit in the vector itself, longer ones behind a pointer.
    private func withBytes(_ vector: duckdb_vector?, _ row: Int, _ body: (UnsafeBufferPointer<UInt8>) -> JSONValue) -> JSONValue {
        let slot = duckdb_vector_get_data(vector)!.assumingMemoryBound(to: duckdb_string_t.self) + row
        let length = Int(duckdb_string_t_length(slot.pointee))
        let bytes = UnsafeRawPointer(duckdb_string_t_data(slot)!).assumingMemoryBound(to: UInt8.self)
        return body(UnsafeBufferPointer(start: bytes, count: length))
    }

    /// Every whole number up to 2^53 fits a Double.
    private static func integer(_ value: some BinaryInteger & CustomStringConvertible) -> JSONValue {
        value.magnitude <= 1 << 53 ? .number(Double(value)) : .string(value.description)
    }

    /// Up to 15 digits always survive a trip through Double.
    private static func decimal(_ digits: Int128, scale: Int) -> JSONValue {
        let all = String(digits.magnitude)
        let padded = String(repeating: "0", count: max(0, scale + 1 - all.count)) + all
        let text = (digits < 0 ? "-" : "") + padded.dropLast(scale) + (scale > 0 ? "." + padded.suffix(scale) : "")
        return all.count <= 15 ? .number(Double(text) ?? .nan) : .string(text)
    }
}

private extension Int128 {
    init(_ value: duckdb_hugeint) { self = Int128(value.upper) << 64 | Int128(value.lower) }
}
