import base64
import io
import json
import os
import subprocess
import unittest
import zipfile

from docx import Document
from openpyxl import Workbook, load_workbook
from PIL import Image
from pypdf import PdfReader, PdfWriter

from document_edit import process, ToolError


def stored(obj):
    buffer = io.BytesIO()
    obj.save(buffer)
    return buffer.getvalue()


class DocumentToolsTest(unittest.TestCase):
    def call(self, operation, extension, data, **args):
        request = {"op": operation, "extension": extension,
                   "input": base64.b64encode(data).decode(), "args": args}
        worker = os.environ.get("ASTRALIS_TEST_DOCUMENT_WORKER")
        if worker:
            child_env = {k: v for k, v in os.environ.items()
                         if k.lower() in ("systemroot", "windir", "temp", "tmp")}
            result = subprocess.run([worker], input=json.dumps(request).encode() + b"\n",
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True, timeout=30,
                                    env=child_env)
            response = json.loads(result.stdout)
            if "error" in response:
                raise ToolError(response["error"])
        else:
            response = process(request)
        return base64.b64decode(response["bytes"]) if "bytes" in response else response["text"]

    def test_word_unique_edit_and_duplicate_rejection(self):
        doc = Document()
        doc.add_paragraph("前缀 旧内容 后缀").runs[0].bold = True
        doc.add_paragraph("另一段")
        original = stored(doc)
        self.assertIn("旧内容", self.call("document_inspect", "docx", original))
        edited = self.call("document_edit", "docx", original, action="replace_text", old_text="旧内容", new_text="新内容")
        result = Document(io.BytesIO(edited))
        self.assertEqual(result.paragraphs[0].text, "前缀 新内容 后缀")
        self.assertTrue(result.paragraphs[0].runs[0].bold)
        self.assertEqual(result.paragraphs[1].text, "另一段")
        doc.add_paragraph("旧内容")
        with self.assertRaises(ToolError):
            self.call("document_edit", "docx", stored(doc), action="replace_text", old_text="旧内容", new_text="X")
        overlapping = Document()
        overlapping.add_paragraph("aaa")
        with self.assertRaises(ToolError):
            self.call("document_edit", "docx", stored(overlapping), action="replace_text", old_text="aa", new_text="X")

    def test_excel_cells_and_literal_formula(self):
        book = Workbook()
        book.active.title = "计划"
        book.active["A1"] = 42
        original = stored(book)
        self.assertIn("A1=42", self.call("document_inspect", "xlsx", original))
        edited = self.call("document_edit", "xlsx", original, action="set_cell", sheet="计划", cell="B2", value="=1+1")
        result = load_workbook(io.BytesIO(edited))
        self.assertEqual(result.active["A1"].value, 42)
        self.assertEqual(result.active["B2"].data_type, "s")
        updated = self.call("document_edit", "xlsx", edited, action="set_cell", sheet="计划", cell="B2", value="=1+1", formula=True)
        self.assertEqual(load_workbook(io.BytesIO(updated)).active["B2"].data_type, "f")
        with self.assertRaises(ToolError):
            self.call("document_edit", "xlsx", original, action="set_cell", sheet="计划", cell="A1")

    def test_pdf_rotate_and_annotation(self):
        writer = PdfWriter()
        writer.add_blank_page(width=400, height=400)
        buffer = io.BytesIO()
        writer.write(buffer)
        original = buffer.getvalue()
        self.assertIn("共 1 页", self.call("document_inspect", "pdf", original))
        rotated = self.call("document_edit", "pdf", original, action="rotate", page=1, degrees=90)
        self.assertEqual(PdfReader(io.BytesIO(rotated)).pages[0].rotation, 90)
        annotated = self.call("document_edit", "pdf", rotated, action="annotate", page=1, new_text="审阅意见")
        page = PdfReader(io.BytesIO(annotated)).pages[0]
        self.assertEqual(page["/Annots"][0].get_object()["/Contents"], "审阅意见")

    def test_image_operations_and_bounds(self):
        img = Image.new("RGB", (20, 10), (100, 20, 200))
        buffer = io.BytesIO()
        img.save(buffer, format="PNG")
        source = buffer.getvalue()
        self.assertIn("20 × 10", self.call("document_inspect", "png", source))
        out = self.call("document_edit", "png", source, action="rotate", degrees=90)
        self.assertEqual(Image.open(io.BytesIO(out)).size, (10, 20))
        out = self.call("document_edit", "png", out, action="crop", x=1, y=2, width=5, height=6)
        out = self.call("document_edit", "png", out, action="resize", width=30, height=40)
        self.assertEqual(Image.open(io.BytesIO(out)).size, (30, 40))
        with self.assertRaises(ToolError):
            self.call("document_edit", "png", source, action="crop", x=-1, y=0, width=5, height=5)

    def test_archive_list_and_read_reject_sensitive_and_traversal(self):
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as archive:
            archive.writestr("safe/note.txt", "hello")
            archive.writestr("../escaped.txt", "bad")
            archive.writestr("secret.txt", "private")
        data = buffer.getvalue()
        listing = self.call("archive_list", "zip", data)
        self.assertIn("safe/note.txt", listing)
        self.assertNotIn("escaped", listing)
        self.assertNotIn("secret", listing)
        self.assertEqual(self.call("archive_read", "zip", data, entry="safe/note.txt"), "hello")
        for unsafe in ("../escaped.txt", "secret.txt"):
            with self.assertRaises(ToolError):
                self.call("archive_read", "zip", data, entry=unsafe)


if __name__ == "__main__":
    unittest.main()
