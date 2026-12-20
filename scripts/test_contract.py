#!/usr/bin/env python3
"""MCP contract regression checks; run after building on macOS.

    python3 -m unittest discover -s scripts -p test_contract.py
"""

import unittest

from test_mcp import MCPClient, SERVER_BIN


class ContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.client = MCPClient(SERVER_BIN)
        cls.client.initialize()
        cls.tools = {tool["name"]: tool for tool in cls.client.list_tools()}

    @classmethod
    def tearDownClass(cls):
        cls.client.close()

    def test_published_argument_types(self):
        for name, tool in self.tools.items():
            with self.subTest(tool=name):
                properties = tool["inputSchema"]["properties"]
                # These write no dump and no screenshot: no common options
                if name not in ("handsfree_list_apps", "handsfree_clipboard", "handsfree_find"):
                    self.assertEqual(properties["includeScreenshot"]["type"], "boolean")
                if "pid" in properties:
                    self.assertEqual(properties["pid"]["type"], "integer")
                for field in ("deltaX", "deltaY"):
                    if field in properties:
                        self.assertEqual(properties[field]["type"], "integer")
                for field in ("x", "y", "width", "height"):
                    if field in properties:
                        self.assertEqual(properties[field]["type"], "number")
        click = self.tools["handsfree_click_and_traverse"]["inputSchema"]["properties"]
        self.assertEqual(click["requireUniqueMatch"]["type"], "boolean")

    def test_invalid_scroll_deltas_do_not_close_connection(self):
        name = "handsfree_scroll_and_traverse"
        for field in ("deltaX", "deltaY"):
            for value in (-2147483649, 2147483648):
                with self.subTest(field=field, value=value):
                    arguments = {"pid": 1, "x": 0, "y": 0, "deltaY": 0, field: value}
                    response = self.client.send("tools/call", {"name": name, "arguments": arguments})
                    self.assertTrue(response.get("result", {}).get("isError") or response.get("error"))
                    self.assertEqual(len(self.client.list_tools()), len(self.tools))


if __name__ == "__main__":
    unittest.main()
