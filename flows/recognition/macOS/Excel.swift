import Foundation

extension RecognitionOutput {
    private static func escape(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 32 || [9,10,13].contains($0.value) })
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func sheet(_ rows: [PageResult]) -> String {
        var table = [["副本页码", "原页码", "状态", "命中规则", "匹配结果", "PC 复核", "待核对"]]
        for (i, page) in rows.enumerated() {
            let row = page.match
            table.append([String(i+1), String(page.id), page.status, row.value.isEmpty ? "" : row.name,
                          row.value, row.pc ?? "", page.pending ? "是" : "否"])
        }
        // Excel 的列宽以数字字符为单位，中文按双宽估算并留出筛选按钮空间。
        func units(_ line: Substring) -> Int {
            line.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
        }
        let sizes = table.map { row in
            row.map { $0.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(units) }
        }
        var widths = [16, 16, 20, 24, 32, 32, 15]
        for row in sizes {
            for i in widths.indices {
                widths[i] = max(widths[i], min(64, (row[i].max() ?? 0) * 5 / 4 + 6))
            }
        }
        var xml = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetViews><sheetView workbookViewId="0" showGridLines="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><cols>
        """
        for (i, width) in widths.enumerated() {
            xml += #"<col min="\#(i+1)" max="\#(i+1)" width="\#(width)" customWidth="1"/>"#
        }
        xml += "</cols><sheetData>"
        let columns = Array("ABCDEFG")
        for (r, row) in table.enumerated() {
            var lines = 1
            for c in widths.indices {
                let capacity = (widths[c] - 4) * 4 / 5
                let count = sizes[r][c].reduce(0) { $0 + max(1, ($1 + capacity - 1) / capacity) }
                lines = max(lines, count)
            }
            let height = r == 0 ? 32 : min(409, 10 + lines * 20)
            let style = r == 0 ? 1 : (r.isMultiple(of: 2) ? 3 : 2)
            xml += #"<row r="\#(r+1)" ht="\#(height)" customHeight="1">"#
            for (c, value) in row.enumerated() {
                let ref = "\(columns[c])\(r+1)"
                let cell = #"<c r="\#(ref)" s="\#(style)""#
                if r > 0 && c < 2 {
                    xml += cell + "><v>\(value)</v></c>"
                } else {
                    xml += cell + #" t="inlineStr"><is><t xml:space="preserve">\#(escape(value))</t></is></c>"#
                }
            }
            xml += "</row>"
        }
        return xml + #"</sheetData><autoFilter ref="A1:G\#(table.count)"/></worksheet>"#
    }

    func writeResults(_ rows: [PageResult]) throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        func write(_ path: String, _ xml: String) throws {
            let url = temp.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(xml.utf8).write(to: url)
        }
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006/relationships"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let mime = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        try write("[Content_Types].xml", """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="\(mime).sheet.main+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="\(mime).styles+xml"/>
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="\(mime).worksheet+xml"/></Types>
        """)
        try write("_rels/.rels", """
        <Relationships xmlns="\(package)"><Relationship Id="rId1" Type="\(rel)/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        try write("xl/workbook.xml", """
        <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="识别结果" sheetId="1" r:id="rId1"/></sheets></workbook>
        """)
        try write("xl/_rels/workbook.xml.rels", """
        <Relationships xmlns="\(package)">
        <Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/>
        <Relationship Id="rId2" Type="\(rel)/styles" Target="styles.xml"/></Relationships>
        """)
        let fills = ["FF17476B","FFFFFFFF","FFE7F3FB"].map {
            #"<fill><patternFill patternType="solid"><fgColor rgb="\#($0)"/><bgColor indexed="64"/></patternFill></fill>"#
        }.joined()
        let formats = (2...4).map {
            #"<xf numFmtId="0" fontId="\#($0 == 2 ? 1 : 0)" fillId="\#($0)" borderId="0" xfId="0" applyFill="1" applyFont="1" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf>"#
        }.joined()
        try write("xl/styles.xml", """
        <styleSheet xmlns="\(main)">
        <fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font></fonts>
        <fills count="5"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>\(fills)</fills>
        <borders count="1"><border/></borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <cellXfs count="4"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>\(formats)</cellXfs>
        <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """)
        try write("xl/worksheets/sheet1.xml", Self.sheet(rows))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = temp
        zip.arguments = ["-q", "-r", "result.xlsx", "[Content_Types].xml", "_rels", "xl"]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw ReaderError("Excel 打包失败。") }
        try Data(contentsOf: temp.appendingPathComponent("result.xlsx")).write(to: xlsx, options: .atomic)
    }
}
