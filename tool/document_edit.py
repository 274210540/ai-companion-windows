"""Bounded in-memory document tools. No user paths or shell commands are accepted."""

import base64
import io
import json
import re
import sys
import warnings
import zipfile

MAX_BYTES = 16 * 1024 * 1024
MAX_EXPANDED = 64 * 1024 * 1024
MAX_TEXT = 4000


class ToolError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ToolError(message)


def checked_zip(data):
    archive = zipfile.ZipFile(io.BytesIO(data))
    infos = archive.infolist()
    require(len(infos) <= 2000, "压缩包条目过多")
    require(sum(i.file_size for i in infos) <= MAX_EXPANDED, "压缩包展开后过大")
    require(len({i.filename for i in infos}) == len(infos), "压缩包有重名条目")
    return archive


def safe_entry(name):
    if not name or "\\" in name or ":" in name or name.startswith("/"):
        return False
    parts = name.rstrip("/").split("/")
    return all(
        p and not p.startswith((".", "$")) and not re.search(
            r"credential|password|secret|token|private.key|api.key|密码|凭据|密钥|验证码|银行卡|[\x00-\x1f]",
            p, re.I) for p in parts
    )


def archive_operation(data, op, args):
    with checked_zip(data) as archive:
        if op == "archive_list":
            return {"text": "\n".join(f"{i.filename} ({i.file_size} bytes)" for i in archive.infolist()
                                      if safe_entry(i.filename))[:MAX_TEXT]}
        name = args.get("entry")
        require(isinstance(name, str) and safe_entry(name), "压缩包内路径不安全")
        item = archive.getinfo(name)
        require(not item.is_dir() and item.file_size <= 256 * 1024, "只读不超过 256 KB 的文本条目")
        require((item.external_attr >> 16) & 0o170000 != 0o120000, "禁止读取链接条目")
        text = archive.read(item).decode("utf-8-sig")
        require("\x00" not in text, "不是 UTF-8 文本条目")
        return {"text": text[:MAX_TEXT]}


def paragraphs(doc):
    yield from doc.paragraphs
    for table in doc.tables:
        seen = set()
        for row in table.rows:
            for cell in row.cells:
                if cell._tc in seen:
                    continue
                seen.add(cell._tc)
                yield from cell.paragraphs


def document_operation(data, ext, op, args):
    if ext in ("docx", "xlsx"):
        with checked_zip(data) as package:
            names = [name.lower() for name in package.namelist()]
            require(not any("vbaproject" in name for name in names), "不处理包含宏的文档")
            if ext == "xlsx" and op == "document_edit":
                require(not any(name.startswith(("xl/drawings/", "xl/pivot", "xl/slicers/",
                                                 "xl/externallinks/")) for name in names),
                        "工作簿包含图形、透视表、切片器或外部链接，暂不支持安全编辑")
    output = io.BytesIO()
    if ext == "docx":
        from docx import Document

        doc = Document(io.BytesIO(data))
        lines = list(paragraphs(doc))
        if op == "document_inspect":
            return {"text": "\n".join(p.text for p in lines)[:MAX_TEXT]}
        require(args.get("action") == "replace_text", "Word 支持替换唯一正文或表格内文本")
        old, new = args.get("old_text"), args.get("new_text")
        require(isinstance(old, str) and old and isinstance(new, str), "请提供原文与替换内容")
        matches = [p.text for p in lines if old in p.text]
        require(len(matches) == 1 and matches[0].find(old, matches[0].find(old) + 1) == -1,
                "原文不存在或不唯一")
        runs = [r for p in lines for r in p.runs if old in r.text]
        require(len(runs) == 1, "原文跨多个格式片段，请选择单一格式片段")
        require(all(child.tag.rsplit("}", 1)[-1] in ("rPr", "t") for child in runs[0]._r),
                "原文所在片段含图像或其他富文本元素，无法安全替换")
        runs[0].text = runs[0].text.replace(old, new, 1)
        doc.save(output)
    elif ext == "xlsx":
        import openpyxl

        with warnings.catch_warnings():
            warnings.simplefilter("error", UserWarning)
            book = openpyxl.load_workbook(io.BytesIO(data), keep_links=True, rich_text=True)
        if op == "document_inspect":
            names = ", ".join(book.sheetnames)
            sheet = book[args["sheet"]] if args.get("sheet") else book.active
            lines = [f"工作表：{names}", f"当前：{sheet.title}"]
            for row in sheet.iter_rows(min_row=1, max_row=min(sheet.max_row, 30),
                                       max_col=min(sheet.max_column, 12)):
                lines.append(" | ".join(f"{c.coordinate}={str(c.value)[:200]}" for c in row if c.value is not None))
            return {"text": "\n".join(lines)[:MAX_TEXT]}
        require(args.get("action") == "set_cell", "Excel 支持设置指定工作表单元格")
        sheet_name, address, value = args.get("sheet"), args.get("cell"), args.get("value")
        require("value" in args, "必须明确提供单元格值，清空单元格请使用 null")
        require(sheet_name in book.sheetnames and isinstance(address, str) and
                re.fullmatch(r"[A-Z]{1,3}[1-9][0-9]{0,6}", address), "工作表或单元格地址无效")
        require(value is None or type(value) in (str, int, float, bool), "单元格值必须为文本、数字、布尔值或 null")
        require(not isinstance(value, str) or len(value) <= 32000, "单元格文本过长")
        cell = book[sheet_name][address]
        require(cell.row <= 1048576 and cell.column <= 16384, "单元格超出 Excel 范围")
        cell.value = value
        if isinstance(value, str) and value.startswith("=") and args.get("formula") is not True:
            cell.data_type = "s"
        book.save(output)
    elif ext == "pdf":
        from pypdf import PdfReader, PdfWriter
        from pypdf.annotations import Text

        reader = PdfReader(io.BytesIO(data), strict=True)
        require(not reader.is_encrypted and 1 <= len(reader.pages) <= 200, "PDF 已加密或页数超限")
        page = args.get("page", 1)
        require(type(page) is int and 1 <= page <= len(reader.pages), "PDF 页码超出范围")
        if op == "document_inspect":
            return {"text": f"共 {len(reader.pages)} 页，第 {page} 页文本：\n" +
                    (reader.pages[page - 1].extract_text() or "")[:MAX_TEXT]}
        writer = PdfWriter(clone_from=reader)
        action = args.get("action")
        if action == "rotate":
            degrees = args.get("degrees")
            require(type(degrees) is int and degrees in (90, 180, 270), "旋转角度必须是 90、180 或 270")
            writer.pages[page - 1].rotate(degrees)
        elif action == "annotate":
            text = args.get("new_text")
            require(isinstance(text, str) and 0 < len(text) <= 500, "请提供 1–500 字 PDF 批注")
            box = writer.pages[page - 1].mediabox
            left, bottom = float(box.left), float(box.bottom)
            width, height = float(box.width), float(box.height)
            require(width > 40 and height > 40, "PDF 页面过小")
            writer.add_annotation(page_number=page - 1, annotation=Text(
                text=text, rect=(left+10, bottom+10, left+30, bottom+30)))
        else:
            raise ToolError("PDF 支持指定页面旋转或添加批注")
        writer.write(output)
    elif ext in ("png", "jpg", "jpeg", "webp"):
        from PIL import Image, ImageOps

        Image.MAX_IMAGE_PIXELS = 20_000_000
        warnings.simplefilter("error", Image.DecompressionBombWarning)
        with Image.open(io.BytesIO(data)) as original:
            expected = {"png":"PNG", "jpg":"JPEG", "jpeg":"JPEG", "webp":"WEBP"}[ext]
            require(original.format == expected and not getattr(original, "is_animated", False),
                    "图片格式不匹配或包含动画")
            img = ImageOps.exif_transpose(original)
            if op == "document_inspect":
                return {"text": f"{expected}，{img.width} × {img.height}，色彩模式 {img.mode}"}
            action = args.get("action")
            if action == "rotate":
                degrees = args.get("degrees")
                require(type(degrees) is int and degrees in (90, 180, 270), "旋转角度必须为 90、180 或 270")
                img = img.rotate(degrees, expand=True)
            elif action == "resize":
                width, height = args.get("width"), args.get("height")
                require(type(width) is int and type(height) is int and 0 < width <= 8192 and
                        0 < height <= 8192 and width*height <= 20_000_000, "尺寸无效或过大")
                img = img.resize((width, height), Image.Resampling.LANCZOS)
            elif action == "crop":
                x, y, width, height = (args.get(k) for k in ("x", "y", "width", "height"))
                require(all(type(v) is int for v in (x,y,width,height)) and x >= 0 and y >= 0 and
                        width > 0 and height > 0 and x+width <= img.width and y+height <= img.height, "裁剪范围超出图片")
                img = img.crop((x,y,x+width,y+height))
            else:
                raise ToolError("图片支持旋转、缩放、裁剪")
            if expected == "JPEG" and img.mode not in ("RGB", "L"):
                img = img.convert("RGB")
            img.save(output, format=expected, **({"quality": 95} if expected == "JPEG" else {}))
    else:
        raise ToolError("仅支持 docx、xlsx、pdf、png、jpg、jpeg、webp")
    require(0 < output.tell() <= MAX_BYTES, "编辑结果为空或超过 16 MB")
    return {"bytes": base64.b64encode(output.getvalue()).decode("ascii")}


def process(request):
    op = request["op"]
    ext = request["extension"]
    data = base64.b64decode(request["input"], validate=True)
    require(0 < len(data) <= MAX_BYTES, "输入文件为空或超过 16 MB")
    args = request.get("args", {})
    if op in ("archive_list", "archive_read"):
        require(ext == "zip", "只支持 ZIP 压缩包")
        return archive_operation(data, op, args)
    require(op in ("document_inspect", "document_edit"), "不支持的操作")
    return document_operation(data, ext, op, args)


if __name__ == "__main__":
    try:
        result = process(json.loads(sys.stdin.buffer.readline(24 * 1024 * 1024)))
        sys.stdout.write(json.dumps(result, ensure_ascii=True))
    except Exception as error:
        # Do not echo parsing exceptions that may contain private document text.
        message = str(error) if isinstance(error, ToolError) else "文件格式、内容或编辑参数无效"
        sys.stdout.write(json.dumps({"error": message}, ensure_ascii=True))
