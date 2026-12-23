import Foundation

/// Deterministic encoding/decoding of `project.json` (and other Core JSON files).
public enum ProjectCoding {
    /// Transforms a project JSON document from schema version N to N+1.
    public typealias Migration = @Sendable (JSONValue) throws -> JSONValue

    /// Migrations keyed by the schema version they upgrade *from*. Empty while only v1 exists.
    static let migrations: [Int: Migration] = [:]

    /// Pretty, sorted keys, unescaped slashes.
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Canonical bytes for any value (pretty, sorted, trailing newline).
    public static func encodeCanonical<T: Encodable>(_ value: T) throws(StoreError) -> Data {
        do {
            var data = try makeEncoder().encode(value)
            data.append(0x0A)
            return data
        } catch {
            throw .io(path: "<encode \(T.self)>", message: String(describing: error))
        }
    }

    /// Single-line canonical bytes (sorted keys), for JSONL.
    public static func encodeLine<T: Encodable>(_ value: T) throws(StoreError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(value)
        } catch {
            throw .io(path: "<encode \(T.self)>", message: String(describing: error))
        }
    }

    public static func encode(_ project: Project) throws(StoreError) -> Data {
        let data = try encodeCanonical(project)
        // What could not be opened again must not be saved.
        if let json = try? JSONDecoder().decode(JSONValue.self, from: data), let problem = ProjectLimits.problem(in: json) {
            throw .mutationFailed(command: "edit", message: problem + ", which no video can have; nothing was changed")
        }
        return data
    }

    /// Decodes a project, checking `schemaVersion` and running migrations if needed.
    public static func decode(_ data: Data, path: String = "project.json") throws(StoreError) -> Project {
        let json: JSONValue
        do {
            json = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw .decode(path: path, message: ReadableDecoding.message(error))
        }
        guard let schemaVersion = json["schemaVersion"]?.intValue else {
            throw .decode(path: path, message: "missing or non-integer schemaVersion")
        }
        guard schemaVersion >= 1, schemaVersion <= Project.currentSchemaVersion else {
            throw .unsupportedSchemaVersion(schemaVersion)
        }
        if let problem = ProjectLimits.problem(in: json) { throw .decode(path: path, message: problem + ", which no video can have") }
        var input = data
        if schemaVersion != Project.currentSchemaVersion {
            let migrated = try migrate(json, from: schemaVersion)
            do {
                input = try JSONEncoder().encode(migrated)
            } catch {
                throw .decode(path: path, message: ReadableDecoding.message(error))
            }
        }
        do {
            return try JSONDecoder().decode(Project.self, from: input)
        } catch {
            throw .decode(path: path, message: ReadableDecoding.message(error))
        }
    }

    /// Applies migrations from `version` up to `Project.currentSchemaVersion`. No-op for v1.
    public static func migrate(_ json: JSONValue, from version: Int) throws(StoreError) -> JSONValue {
        var current = json
        var v = version
        while v < Project.currentSchemaVersion {
            guard let step = migrations[v] else { throw .unsupportedSchemaVersion(version) }
            do {
                current = try step(current)
            } catch {
                throw .decode(path: "<migrate v\(v)>", message: ReadableDecoding.message(error))
            }
            v += 1
        }
        return current
    }
}
