// The records that sync keeps in the user's iCloud zone, as plain values without CloudKit types (`docs/sync.md`, Record types). The CloudKit conversion turns them into `CKRecord` values and back; the merge, the comparison with the mirror, and the session mapping work on these values alone.
import Foundation

/// The kind of a record, named as its CloudKit record type.
public enum SyncRecordType: String, CaseIterable, Hashable, Sendable {
    case persona = "Persona"
    case space = "Space"
    case folder = "Folder"
    case favorite = "Favorite"
    case tab = "Tab"
    case setting = "Setting"
    case plugin = "Plugin"
    case remoteTabs = "RemoteTabs"
    case siteRule = "SiteRule"

    /// The fields this build reads and writes for the type. Any other field in a record came from a newer build, or from an older build, as a removed live folder's `live` does, and this build keeps it unchanged (`docs/sync.md`, Schema versions).
    public var fields: Set<SyncField> {
        switch self {
        case .persona: [.name, .order, .favoriteRows]
        case .space: [.persona, .name, .symbol, .tint, .homeURL, .order]
        case .folder: [.persona, .space, .parent, .name, .tint, .order]
        case .favorite: [.persona, .url, .title, .order]
        case .tab: [.persona, .space, .folder, .url, .title, .customTitle, .engine, .order]
        case .setting: [.value]
        case .plugin: [.persona, .pluginID, .manifestID, .name, .kind, .source, .enabled, .settings, .grant, .engine, .counterpartID]
        case .remoteTabs: [.persona, .space, .deviceID, .deviceName, .tabs]
        case .siteRule: [.host, .exactHost, .pathPrefix, .persona, .space, .window]
        }
    }

    /// Records in the sidebar graph; settings, plugins, and remote tabs are applied separately.
    public var isSidebar: Bool { self != .setting && self != .plugin && self != .remoteTabs }

    /// Fields that only make sense together, so the merge treats each group as one unit (`docs/sync.md`, Conflicts; sync decision 3): a pinned tab's or folder's place, and a saved page. Every other field is a unit of its own.
    public var fieldGroups: [Set<SyncField>] {
        switch self {
        case .folder: [[.space, .parent, .order]]
        case .favorite: [[.url, .title]]
        case .tab: [[.space, .folder, .order], [.url, .title]]
        case .plugin: [[.pluginID, .manifestID, .kind, .source, .grant, .engine, .counterpartID]]
        case .remoteTabs: [[.persona, .space, .deviceID, .deviceName, .tabs]]
        case .siteRule: [[.host, .exactHost, .pathPrefix], [.persona, .space, .window]]
        case .persona, .space, .setting: []
        }
    }
}

/// A field name that this build uses. Records key their fields by the raw name, so a field from a newer build, which has no case here, stays in `SyncRecord.fields` too.
public enum SyncField: String, CaseIterable, Hashable, Sendable {
    case persona
    case space
    case folder
    case parent
    case name
    case symbol
    case tint
    case homeURL
    case url
    case title
    case customTitle
    case engine
    case order
    case favoriteRows
    case value
    case pluginID
    case manifestID
    case kind
    case source
    case enabled
    case settings
    case grant
    case counterpartID
    case deviceID
    case deviceName
    case tabs
    case host
    /// A site rule's own `host` followed by its `pathPrefix` when the rule matches only that host. A rule without it, or whose host and prefix no longer equal it because an earlier build changed either without knowing this field, also covers the host's subdomains, as every rule did before (`docs/sync.md`, Schema versions).
    case exactHost
    case pathPrefix
    case window
}

/// A field's value.
public enum SyncValue: Hashable, Sendable {
    /// A name, title, address, raw value, or setting value.
    case text(String)
    /// An `order` sort key.
    case number(Double)
    /// Another record of the zone, by its record name, such as a tab's space.
    case reference(String)
}

/// One record of the zone. Its record name is unique within the zone whatever its type. A field that the record lacks has no value, such as `folder` on a tab outside folders.
public struct SyncRecord: Hashable, Sendable {
    /// The record format that this build writes (`docs/sync.md`, Schema versions).
    public static let currentSchemaVersion = 4

    public var recordType: SyncRecordType
    public var recordName: String
    /// Every field the record has, by raw field name, including fields this build does not know.
    public var fields: [String: SyncValue]
    /// When a Mac found each field's latest edit, by raw field name, including fields the record has lost and fields this build does not know. A field keeps its time until its value changes. Conflicts compare these times (sync decision 3).
    public var fieldModifiedAt: [String: Date]
    /// When the Mac that wrote the record found its latest edit. A merge unit whose fields have no time in `fieldModifiedAt` counts as edited then.
    public var modifiedAt: Date
    /// The record format version of the build that wrote the record.
    public var schemaVersion: Int

    public init(recordType: SyncRecordType, recordName: String, fields: [String: SyncValue] = [:], fieldModifiedAt: [String: Date] = [:], modifiedAt: Date, schemaVersion: Int = SyncRecord.currentSchemaVersion) {
        self.recordType = recordType
        self.recordName = recordName
        self.fields = fields
        self.fieldModifiedAt = fieldModifiedAt
        self.modifiedAt = modifiedAt
        self.schemaVersion = schemaVersion
    }

    /// A field this build knows. Setting nil removes the field.
    public subscript(field: SyncField) -> SyncValue? {
        get { fields[field.rawValue] }
        set { fields[field.rawValue] = newValue }
    }
}
