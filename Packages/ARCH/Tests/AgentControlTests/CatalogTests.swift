// The tool catalog against the design's table (docs/agents.md, Tools ▸ Catalog): every tool with its class and notes, names valid for MCP and `AITool`, input schemas that parse with their required parameters among their properties and no top-level combinators, annotations that follow the classes, and the per-call limits in the schemas.
import AgentControl
import Foundation
import Testing

@Suite struct CatalogTests {
    @Test func theCatalogHoldsTheDesignsToolsWithTheirClassesAndNotes() {
        let expected: [(String, AgentToolClass, AgentTool.Traits)] = [
            ("session_info", .reads, []), ("begin_stage", .reads, []), ("list_spaces", .reads, []), ("list_tabs", .reads, []), ("request_tab", .reads, [.waitsForUser]),
            ("open_tab", .navigates, []), ("navigate", .navigates, []), ("close_tab", .navigates, [.destructive]),
            ("snapshot", .reads, []), ("read_text", .reads, []), ("screenshot", .reads, []),
            ("click", .interacts, []), ("type", .interacts, []), ("press", .interacts, []), ("select_option", .interacts, []),
            ("scroll", .interacts, [.allowedInReadOnly]), ("hover", .interacts, [.allowedInReadOnly]), ("drag", .interacts, []),
            ("run_script", .interacts, []), ("read_cookies", .reads, []), ("choose_files", .interacts, []), ("answer_sign_in", .interacts, []), ("answer_dialog", .interacts, []), ("set_cookie", .interacts, []), ("delete_cookies", .interacts, [.destructive]),
            ("list_files", .reads, []), ("read_file", .reads, []), ("write_file", .interacts, []),
            ("run_command", .interacts, []), ("install_plugin", .interacts, []), ("watch_tab", .reads, []), ("list_watches", .reads, []), ("unwatch", .reads, []),
            ("list_sessions", .reads, []), ("read_session", .reads, []), ("schedule_ping", .reads, []), ("list_pings", .reads, []), ("cancel_ping", .reads, []),
            ("wait_for", .reads, []), ("list_downloads", .reads, []), ("search_history", .reads, [.needsHistoryScope]),
            ("ask_user", .reads, [.waitsForUser]), ("request_approval", .sensitive, [.waitsForUser]), ("hand_to_user", .reads, [.waitsForUser]),
            ("approval_wait", .reads, [.waitsForUser]), ("guide", .reads, []),
            ("list_sidebar", .reads, [.waitsForUser]), ("move_tab", .interacts, [.waitsForUser]), ("create_folder", .interacts, [.waitsForUser]),
            ("rename_folder", .interacts, [.waitsForUser]), ("move_folder", .interacts, [.waitsForUser]),
            ("delete_folder", .interacts, [.waitsForUser, .destructive]), ("close_sidebar_tab", .interacts, [.waitsForUser, .destructive]),
            ("create_space", .interacts, [.waitsForUser]), ("rename_space", .interacts, [.waitsForUser]), ("delete_space", .interacts, [.waitsForUser, .destructive]),
            ("show_space", .interacts, [.waitsForUser]), ("add_favorite", .interacts, [.waitsForUser]), ("remove_favorite", .interacts, [.waitsForUser, .destructive]),
            ("move_favorite", .interacts, [.waitsForUser]), ("show_tab", .interacts, [.waitsForUser]), ("reopen_closed_tab", .interacts, [.waitsForUser]),
            ("split_view", .interacts, [.waitsForUser]), ("end_split_view", .interacts, [.waitsForUser]), ("set_tab_engine", .interacts, [.waitsForUser]),
            ("control_media", .interacts, [.waitsForUser]), ("set_appearance", .interacts, [.waitsForUser]),
            ("list_plugins", .reads, []), ("set_plugin_enabled", .interacts, [.waitsForUser]), ("remove_plugin", .interacts, [.waitsForUser, .destructive]),
            ("set_plugin_private_windows", .interacts, [.waitsForUser]), ("revoke_plugin_access", .interacts, [.waitsForUser]),
            ("allow_extension_on_site", .interacts, [.waitsForUser]), ("run_extension_action", .interacts, [.waitsForUser]),
            ("set_plugin_setting", .interacts, [.waitsForUser]), ("install_web_store_extension", .interacts, [.waitsForUser]),
        ]
        // The core and plugin tools come first; each later area's tests check its own tools.
        #expect(Array(AgentToolCatalog.tools.map(\.name).prefix(expected.count)) == expected.map(\.0))
        for (name, toolClass, traits) in expected {
            let tool = AgentToolCatalog.tool(named: name)
            #expect(tool?.toolClass == toolClass, "\(name)")
            #expect(tool?.traits == traits, "\(name)")
        }
        #expect(AgentToolCatalog.tool(named: "evaluate") == nil)
    }

    @Test func namesAreValidForMCPAndAIToolAndUnique() throws {
        let valid = try Regex("^[a-z0-9_]{1,64}$")
        for tool in AgentToolCatalog.tools + [AgentToolCatalog.renameTab, AgentToolCatalog.watchEvents, AgentToolCatalog.sessionTabRequest] {
            #expect(tool.name.wholeMatch(of: valid) != nil, "\(tool.name)")
            for parameter in tool.parameters { #expect(parameter.name.wholeMatch(of: valid) != nil, "\(tool.name).\(parameter.name)") }
            #expect(Set(tool.parameters.map(\.name)).count == tool.parameters.count, "\(tool.name) repeats a parameter")
        }
        #expect(Set(AgentToolCatalog.tools.map(\.name)).count == AgentToolCatalog.tools.count)
    }

    @Test func schemasParseAsObjectsWhoseRequiredParametersAreProperties() throws {
        for tool in AgentToolCatalog.tools {
            let schema = try #require(try JSONSerialization.jsonObject(with: tool.inputSchema.encoded()) as? [String: Any], "\(tool.name)")
            #expect(schema["type"] as? String == "object")
            #expect(schema["additionalProperties"] as? Bool == false)
            let properties = try #require(schema["properties"] as? [String: Any])
            #expect(Set(properties.keys) == Set(tool.parameters.map(\.name)))
            let required = schema["required"] as? [String] ?? []
            #expect(required.allSatisfy { properties[$0] != nil }, "\(tool.name)")
            #expect(Set(required) == Set(tool.parameters.filter(\.isRequired).map(\.name)))
            #expect(schema["required"] == nil || !required.isEmpty, "\(tool.name) lists an empty required array")
            for combinator in ["oneOf", "anyOf", "allOf", "not"] { #expect(schema[combinator] == nil, "\(tool.name) uses \(combinator)") }
            for (name, value) in properties {
                let property = try #require(value as? [String: Any])
                #expect(["string", "integer", "boolean", "array"].contains(property["type"] as? String), "\(tool.name).\(name)")
                #expect(!(property["description"] as? String ?? "").isEmpty, "\(tool.name).\(name)")
            }
        }
    }

    @Test func annotationsFollowTheClasses() {
        #expect(AgentToolCatalog.tools.prefix(while: { $0.name != "set_appearance" }).filter { $0.traits.contains(.destructive) }.map(\.name)
                == ["close_tab", "delete_cookies", "delete_folder", "close_sidebar_tab", "delete_space", "remove_favorite"])
        for tool in AgentToolCatalog.tools {
            let annotations = tool.annotations
            #expect(annotations["readOnlyHint"] == .bool(tool.toolClass == .reads), "\(tool.name)")
            #expect(annotations["openWorldHint"] == .bool(tool.toolClass == .navigates || tool.toolClass == .interacts), "\(tool.name)")
            #expect(annotations["destructiveHint"] == .bool(tool.traits.contains(.destructive)), "\(tool.name)")
            #expect(tool.mcpDefinition["name"] == .string(tool.name))
            #expect(tool.mcpDefinition["inputSchema"] == tool.inputSchema)
        }
        #expect(AgentToolCatalog.mcpToolList["tools"] == .array(AgentToolCatalog.tools.map(\.mcpDefinition)))
    }

    @Test func schemasCarryThePerCallLimits() throws {
        func maximum(_ tool: String, _ parameter: String) -> Int? {
            AgentToolCatalog.tool(named: tool)?.parameters.first { $0.name == parameter }?.maximum
        }
        #expect(maximum("snapshot", "max_chars") == AgentLimits.snapshotMaximumCharacters)
        #expect(AgentLimits.snapshotMaximumCharacters == 40_000 && AgentLimits.snapshotDefaultCharacters == 16_000)
        #expect(maximum("read_text", "max_chars") == 20_000)
        #expect(maximum("read_text", "offset") == AgentLimits.readTextMaximumCharacters)
        let wait = try #require(AgentToolCatalog.tool(named: "wait_for")?.parameters.first { $0.name == "timeout_ms" })
        #expect(wait.minimum == 1 && wait.maximum == nil)
        #expect(maximum("search_history", "limit") == 20)
        #expect(maximum("click", "count") == 2)
        let snapshot = try #require(AgentToolCatalog.tool(named: "snapshot"))
        #expect(snapshot.inputSchema["properties"]?["max_chars"]?["maximum"] == 40_000)
        #expect(snapshot.parameters.first { $0.name == "max_chars" }?.description.contains("16,000") == true)
    }

    @Test func tabHandlesAndChoicesAreConstrained() throws {
        let navigate = try #require(AgentToolCatalog.tool(named: "navigate"))
        let tab = try #require(navigate.inputSchema["properties"]?["tab"])
        #expect(tab["pattern"] == "^t[1-9][0-9]*$")
        #expect(navigate.inputSchema["required"] == ["tab"])
        #expect(navigate.inputSchema["properties"]?["action"]?["enum"] == ["back", "forward", "reload"])
        let guide = try #require(AgentToolCatalog.tool(named: "guide"))
        #expect(guide.inputSchema["properties"]?["topic"]?["enum"] == .array(AgentGuideTopic.allCases.map { .string($0.rawValue) }))
        let select = try #require(AgentToolCatalog.tool(named: "select_option"))
        #expect(select.inputSchema["properties"]?["values"]?["minItems"] == 1)
    }

    @Test func pageCodeAndCookiesHaveTheirOwnTools() throws {
        // Page code and cookies come through run_script and the cookie tools, and files through choose_files and the file tools. The mode and the tab range decide every other change to Arch, its plugins among them (docs/agents.md, Modes).
        let fileTools = ["choose_files", "list_files", "read_file", "write_file"]
        #expect(AgentToolCatalog.tools.map(\.name).filter { $0.contains("file") } == fileTools)
        #expect(AgentToolCatalog.tools.map(\.name).filter { $0.contains("script") || $0.contains("cookie") } == ["run_script", "read_cookies", "set_cookie", "delete_cookies"]
            + ["list_persona_cookies", "set_persona_cookie", "delete_persona_cookies", "copy_cookies", "export_cookies", "import_cookies"])
        let scriptWait = try #require(AgentToolCatalog.tool(named: "run_script")?.parameters.first { $0.name == "timeout_ms" })
        #expect(scriptWait.minimum == 1 && scriptWait.maximum == nil)
        #expect(AgentToolCatalog.tool(named: "list_tabs")?.inputSchema["properties"]?["scope"]?["enum"] == ["agent", "shared", "all"])
    }
}
