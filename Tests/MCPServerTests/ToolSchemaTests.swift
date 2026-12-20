import MCP
import Testing

@testable import handsfree_mac

struct ToolSchemaTests {
    private func required(_ tool: Tool) -> [String] {
        tool.inputSchema.objectValue?["required"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    }

    @Test func test_tools_inOrder() {
        #expect(
            allTools.map(\.name) == [
                "handsfree_open_application_and_traverse", "handsfree_list_apps", "handsfree_clipboard",
                "handsfree_click_and_traverse",
                "handsfree_type_and_traverse", "handsfree_press_key_and_traverse",
                "handsfree_scroll_and_traverse", "handsfree_set_value_and_traverse",
                "handsfree_press_ax_and_traverse", "handsfree_set_selected_and_traverse",
                "handsfree_menu_and_traverse", "handsfree_window_and_traverse", "handsfree_drag_and_traverse",
                "handsfree_hover_and_traverse",
                "handsfree_refresh_traversal", "handsfree_find",
            ])
    }

    @Test func test_annotations_onlyReadsAreReadOnly() {
        let readOnly = Set(allTools.filter { $0.annotations.readOnlyHint == true }.map(\.name))
        #expect(readOnly == [listAppsTool.name, refreshTool.name, findTool.name])
    }

    @Test func test_annotations_whatCanLoseDataSaysSo() {
        for tool in [windowTool, menuTool, clipboardTool] {
            #expect(tool.annotations.destructiveHint == true, "\(tool.name)")
        }
        for tool in [clickTool, typeTool, scrollTool, hoverTool, openAppTool] {
            #expect(tool.annotations.destructiveHint == false, "\(tool.name)")
        }
    }

    @Test func test_annotations_everyToolSaysItIsNotOpenWorld() {
        for tool in allTools { #expect(tool.annotations.openWorldHint == false, "\(tool.name)") }
    }

    @Test func test_tools_noRepeatedBoilerplate() {
        for tool in allTools {
            let description = tool.description ?? ""
            #expect(!description.contains("Grep/Read"), "\(tool.name)")
            #expect(!description.contains("REQUIRED."), "\(tool.name)")
        }
    }

    @Test func test_tools_requiredUnchanged() {
        #expect(required(clickTool) == ["pid"])
        #expect(required(scrollTool) == ["pid"])
        #expect(required(setValueTool) == ["pid", "value"])  // x/y or ref, checked by the handler
        #expect(required(pressAXTool) == ["pid"] && required(setSelectedTool) == ["pid"])
        #expect(required(openAppTool) == ["identifier"])
        #expect(required(pressKeyTool) == ["pid", "keyName"])
        #expect(required(dragTool) == ["pid", "fromX", "fromY", "toX", "toY"])
        #expect(required(hoverTool) == ["pid", "x", "y"])
    }

    @Test func test_clipboardTool_schema() {
        let properties = clipboardTool.inputSchema.objectValue?["properties"]?.objectValue
        #expect(required(clipboardTool) == ["action"])
        #expect(properties?["includeScreenshot"] == nil && properties?["text"] != nil)
    }

    @Test func test_windowTool_schema() {
        let properties = windowTool.inputSchema.objectValue?["properties"]?.objectValue
        #expect(required(windowTool) == ["pid", "action"])
        #expect(
            properties?["action"]?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue)
                == ["raise", "move", "resize", "minimize", "restore", "close"])
        #expect(properties?["includeScreenshot"] != nil && properties?["ref"] != nil && properties?["title"] != nil)
    }

    @Test func test_menuTool_schema() {
        let properties = menuTool.inputSchema.objectValue?["properties"]?.objectValue
        #expect(required(menuTool) == ["pid", "path"])
        #expect(properties?["path"]?.objectValue?["type"]?.stringValue == "array")
        #expect(properties?["path"]?.objectValue?["items"]?.objectValue?["type"]?.stringValue == "string")
        #expect(properties?["includeScreenshot"] != nil)
    }
}
