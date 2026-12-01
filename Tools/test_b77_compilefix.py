"""Regression guard for SwiftUI drawing name resolution in the application module.
The guard is a source contract; the real Apple type check is a separate gate.
"""
from pathlib import Path
import re
import unittest
ROOT = Path(__file__).resolve().parents[1]

class DrawingNamespaceTests(unittest.TestCase):
    def test_network_path_keeps_existing_codable_contract(self):
        code = (ROOT / 'Core/TraceCore.swift').read_text(encoding='utf-8')
        self.assertIn('enum Path: String, Codable { case wifi, cellular, wired, other, unavailable }', code)

    def test_drawing_shape_uses_explicit_swiftui_type(self):
        code = (ROOT / 'App/NineBotTraceApp.swift').read_text(encoding='utf-8')
        self.assertIn('func path(in rect: CGRect) -> SwiftUI.Path {', code)
        self.assertIn('var p = SwiftUI.Path()', code)

    def test_all_app_drawings_qualify_path(self):
        for path in (ROOT / 'App').rglob('*.swift'):
            code = path.read_text(encoding='utf-8')
            self.assertNotRegex(code, r'(?<![.\w])Path\s*(?:\(|\{)', str(path))
            self.assertNotRegex(code, r'func\s+path\s*\([^\n]*\)\s*->\s*Path\b', str(path))

if __name__ == '__main__':
    unittest.main()
