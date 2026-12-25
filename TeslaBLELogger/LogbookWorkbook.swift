import Foundation

/// 차계부 워크북의 하루치 행.
///
/// `day`는 해당 연/월의 날짜(1...31)이고, 나머지 값은 시트의
/// C(출발지), D/E/F(거래처 1/2/3), G(거래처주행거리),
/// I(최종도착지), J(도착지주행거리) 열에 들어간다.
/// H/K(실주행)는 항상 공란으로 남긴다.
public struct WorkbookDayRow {
    public var day: Int
    public var departure: String
    public var clients: [String]
    public var clientKm: Int?
    public var destName: String
    public var destKm: Int?

    public init(day: Int,
                departure: String = "",
                clients: [String] = [],
                clientKm: Int? = nil,
                destName: String = "",
                destKm: Int? = nil) {
        self.day = day
        self.departure = departure
        self.clients = clients
        self.clientKm = clientKm
        self.destName = destName
        self.destKm = destKm
    }
}

public enum LogbookWorkbookError: Error, CustomStringConvertible {
    case invalidTemplate(String)
    case unsupported(String)
    case invalidYearMonth

    public var description: String {
        switch self {
        case .invalidTemplate(let message):
            return "차계부 템플릿 오류: \(message)"
        case .unsupported(let message):
            return "지원하지 않는 차계부 템플릿: \(message)"
        case .invalidYearMonth:
            return "연/월이 올바르지 않습니다."
        }
    }
}

/// 원본 차계부 워크북(xlsx) 템플릿을 받아 지정 연/월 시트만 보이게 하고
/// 날짜별 행을 채운 xlsx 데이터를 돌려준다.
///
/// - 서식·스타일·테마·수식은 바꾸지 않고 셀 값만 교체한다.
///   기존 셀의 `s`(스타일) 속성은 그대로 유지한다.
/// - 문자열은 `xl/sharedStrings.xml`에 추가해 참조한다.
/// - 지정 월 시트가 없으면 가장 최근 월 시트를 복제해 이름/제목/날짜/요일을
///   바꾸고 데이터 셀(C~K)을 비운 뒤 채운다. 복제 시트의 프린터 설정
///   바이너리(`printerSettings`)는 복사하지 않고 `pageSetup`의 관계 참조만
///   제거한다(용지 크기·방향 속성은 그대로 남는다).
/// - `clearExistingRows`가 true면 대상 월 시트가 이미 있어도 기존 날짜별 입력(C~K)을
///   모두 비우고 `rows`로만 다시 채운다. 직전 달 차계부 파일을 양식으로 이어 쓸 때
///   이전 달의 출발지·거래처·km·목적지가 남지 않게 하는 용도이며, 남긴 시트가 참조하지
///   않는 `sharedStrings`(이전 달 문자열)도 함께 정리한다.
/// - 나머지 시트는 삭제하지 않고 `state="hidden"`으로 숨긴다.
/// - 수식의 캐시값(L/M 열과 합계 행)을 새 값으로 갱신하고, `calcChain`을
///   제거한 뒤 `fullCalcOnLoad`를 켜서 Excel이 열 때 다시 계산하게 한다.
/// - ZIP 읽기(deflate 해제 포함)와 쓰기(stored)는 외부 라이브러리 없이
///   이 파일 안에서 구현한다. Foundation만 사용한다.
public enum LogbookWorkbook {

    public static func makeWorkbook(template: Data, year: Int, month: Int, rows: [WorkbookDayRow],
                                    clearExistingRows: Bool = false) throws -> Data {
        guard (1900...9999).contains(year), (1...12).contains(month) else {
            throw LogbookWorkbookError.invalidYearMonth
        }

        var entries = try LogbookZip.read(template)

        func entryIndex(_ name: String) -> Int? {
            return entries.firstIndex(where: { $0.name == name })
        }
        func entryString(_ name: String) throws -> String {
            guard let index = entryIndex(name),
                  let string = String(data: entries[index].data, encoding: .utf8) else {
                throw LogbookWorkbookError.invalidTemplate("\(name) 항목이 없거나 UTF-8이 아닙니다.")
            }
            return string
        }

        var workbookXML = try entryString("xl/workbook.xml")
        var relsXML = try entryString("xl/_rels/workbook.xml.rels")
        var contentTypesXML = try entryString("[Content_Types].xml")

        var sheets = try parseSheets(workbookXML)
        guard !sheets.isEmpty else {
            throw LogbookWorkbookError.invalidTemplate("시트가 없습니다.")
        }
        let relMap = parseRelationships(relsXML)

        // 지정 월 시트를 찾고, 없으면 가장 최근 월 시트를 복제한다.
        var targetIndex = sheets.firstIndex(where: { $0.parsedYear == year && $0.parsedMonth == month })
        /// 템플릿에 원래 있던 대상 시트의 위치. 복제한 경우에는 nil.
        /// 남길 시트 하나만 남기면 시트 번호가 0부터 다시 시작하므로,
        /// 이 시트에 딸린 정의된 이름(인쇄 영역)의 localSheetId를 0으로 옮길 때 쓴다.
        let existingTargetIndex = targetIndex
        var clonedPath: String? = nil

        if targetIndex == nil {
            var sourceIndex: Int? = nil
            var bestKey = Int.min
            for (index, sheet) in sheets.enumerated() {
                if let sheetYear = sheet.parsedYear, let sheetMonth = sheet.parsedMonth {
                    let key = sheetYear * 12 + sheetMonth
                    if key > bestKey {
                        bestKey = key
                        sourceIndex = index
                    }
                }
            }
            guard let source = sourceIndex,
                  let sourceTarget = relMap[sheets[source].rid] else {
                throw LogbookWorkbookError.invalidTemplate("복제할 월 시트를 찾지 못했습니다.")
            }
            let sourcePath = normalizedPartPath(sourceTarget)
            var clonedXML = try entryString(sourcePath)
            clonedXML = stripPageSetupRelationship(clonedXML)

            let newSheetNumber = (entries.compactMap({ sheetFileNumber($0.name) }).max() ?? 0) + 1
            let newPath = "xl/worksheets/sheet\(newSheetNumber).xml"
            let newSheetId = (sheets.compactMap({ Int($0.sheetId) }).max() ?? 0) + 1
            let newRid = "rId\((relMap.keys.compactMap({ relationshipNumber($0) }).max() ?? 0) + 1)"
            let newName = sheetName(year: year, month: month)
            let newSheet = SheetInfo(
                name: newName,
                sheetId: String(newSheetId),
                rid: newRid,
                attrs: [("name", newName), ("sheetId", String(newSheetId)), ("r:id", newRid)],
                parsedYear: year,
                parsedMonth: month
            )

            var position = sheets.count
            for (index, sheet) in sheets.enumerated() {
                if let sheetYear = sheet.parsedYear, let sheetMonth = sheet.parsedMonth,
                   sheetYear * 12 + sheetMonth > year * 12 + month {
                    position = index
                    break
                }
            }
            sheets.insert(newSheet, at: position)
            targetIndex = position
            clonedPath = newPath
            entries.append(LogbookZipEntry(name: newPath, data: Data(clonedXML.utf8)))

            relsXML = insertBeforeClosing(
                relsXML,
                closing: "</Relationships>",
                insertion: "<Relationship Id=\"\(newRid)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(newSheetNumber).xml\"/>"
            )
            contentTypesXML = insertBeforeClosing(
                contentTypesXML,
                closing: "</Types>",
                insertion: "<Override PartName=\"/xl/worksheets/sheet\(newSheetNumber).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            )
        }

        guard let target = targetIndex else {
            throw LogbookWorkbookError.invalidTemplate("대상 시트를 정하지 못했습니다.")
        }
        let targetPath: String
        if let clonedPath = clonedPath {
            targetPath = clonedPath
        } else if let targetRel = relMap[sheets[target].rid] {
            targetPath = normalizedPartPath(targetRel)
        } else {
            throw LogbookWorkbookError.invalidTemplate("대상 시트의 관계 정보를 찾지 못했습니다.")
        }
        guard let targetEntry = entryIndex(targetPath) else {
            throw LogbookWorkbookError.invalidTemplate("\(targetPath) 항목이 없습니다.")
        }

        var sharedStrings = try LogbookSharedStrings.load(entries: &entries, relsXML: &relsXML, contentTypesXML: &contentTypesXML)

        let targetXML = try entryString(targetPath)
        // 이미 그 달의 시트가 있던 경우(예: "26' 12월 초안")에는 기존 셀 값을 보존하고
        // 비어 있는 칸만 채운다. 다른 달 시트를 복제한 경우와 clearExistingRows(직전 달
        // 파일을 양식으로 이어 쓰는 경우)에는 데이터를 비우고 새로 채운다.
        let preserveExisting = clonedPath == nil && !clearExistingRows
        var filledXML = fillSheet(targetXML, year: year, month: month, rows: rows,
                                  preserveExisting: preserveExisting,
                                  sharedStrings: &sharedStrings)
        // 사용 범위를 실제 내용에 맞춘다. 양식 시트는 `<dimension ref="A1:M1048576"/>`이고
        // 아주 먼 행(1048576)에 값이 하나 남아 있어, Google Sheets가 시트 하나를 1,363만 셀로
        // 세므로 시트가 많으면 2,000만 셀 한도를 넘는다.
        filledXML = normalizeSheetRange(filledXML)
        entries[targetEntry].data = Data(filledXML.utf8)
        sharedStrings.writeBack(entries: &entries)
        if clearExistingRows {
            // 직전 달 파일을 양식으로 이어 쓸 때는 이전 달의 출발지·거래처 같은 문자열이
            // 파일 안(sharedStrings)에 남지 않도록 남긴 시트가 실제로 참조하는 것만 남긴다.
            filledXML = pruneSharedStrings(entries: &entries, sheetXML: filledXML)
            entries[targetEntry].data = Data(filledXML.utf8)
        }

        // 월별 파일(차계부_YYYY-MM.xlsx)이므로 대상 월 시트 하나만 남긴다.
        // 나머지 시트는 숨기는 것이 아니라 시트 XML·관계·프린터 설정·콘텐츠 형식·
        // 정의된 이름에서 모두 지운다.
        let keptSheet = sheets[target]
        let namedRanges = keptDefinedNameTitles(workbookXML,
                                                localSheetId: existingTargetIndex,
                                                sheetName: keptSheet.name)
        pruneSheets(entries: &entries,
                    relsXML: &relsXML,
                    contentTypesXML: &contentTypesXML,
                    keptSheet: keptSheet,
                    keptPath: targetPath,
                    allSheets: sheets,
                    relMap: relMap,
                    namedRangeTitles: namedRanges)
        workbookXML = singleSheetWorkbook(workbookXML, sheet: keptSheet,
                                          keepLocalSheetId: existingTargetIndex)

        // 남긴 시트만 선택 상태로 맞춘다(서식이 아니라 보기 상태만 바꾼다).
        if let entry = entryIndex(targetPath),
           let xml = String(data: entries[entry].data, encoding: .utf8) {
            let updated = setTabSelected(xml, selected: true)
            if updated != xml {
                entries[entry].data = Data(updated.utf8)
            }
        }

        // sharedStrings의 count/uniqueCount를 남긴 시트 기준 실제 값으로 맞춘다.
        if let entry = entryIndex(targetPath),
           let keptXML = String(data: entries[entry].data, encoding: .utf8) {
            finalizeSharedStringCount(entries: &entries, sheetXML: keptXML)
        }

        // calcChain은 옛 수식 위치 목록이라 제거하고, 열 때 전체 재계산을 켠다.
        entries.removeAll(where: { $0.name == "xl/calcChain.xml" })
        relsXML = removeCalcChainRelationship(relsXML)
        contentTypesXML = removeCalcChainOverride(contentTypesXML)

        if let index = entryIndex("xl/workbook.xml") {
            entries[index].data = Data(workbookXML.utf8)
        }
        if let index = entryIndex("xl/_rels/workbook.xml.rels") {
            entries[index].data = Data(relsXML.utf8)
        }
        if let index = entryIndex("[Content_Types].xml") {
            entries[index].data = Data(contentTypesXML.utf8)
        }

        return try LogbookZip.write(entries)
    }

    // MARK: - 시트 채우기


    /// 워크북의 지정 연/월 시트에 이미 적혀 있는 날짜별 행을 읽어온다.
    /// 엑셀에만 있고 앱 구간 기록에는 없는 수동 행을 앱 목록에 보여줄 때 쓴다.
    public static func readRows(template: Data, year: Int, month: Int) throws -> [WorkbookDayRow] {
        let entries = try LogbookZip.read(template)
        func entryString(_ name: String) throws -> String {
            guard let entry = entries.first(where: { $0.name == name }),
                  let string = String(data: entry.data, encoding: .utf8) else {
                throw LogbookWorkbookError.invalidTemplate("\(name) 항목이 없거나 UTF-8이 아닙니다.")
            }
            return string
        }
        let workbookXML = try entryString("xl/workbook.xml")
        let relsXML = try entryString("xl/_rels/workbook.xml.rels")
        let sheets = try parseSheets(workbookXML)
        guard let sheet = sheets.first(where: { $0.parsedYear == year && $0.parsedMonth == month }),
              let target = parseRelationships(relsXML)[sheet.rid] else {
            return []
        }
        let sheetXML = try entryString(normalizedPartPath(target))

        var shared: [String] = []
        if let entry = entries.first(where: { $0.name == "xl/sharedStrings.xml" }),
           let xml = String(data: entry.data, encoding: .utf8) {
            for match in LogbookXML.allMatches("<si>.*?</si>", in: xml) {
                let item = LogbookXML.substring(xml, match.range)
                var text = ""
                for textMatch in LogbookXML.allMatches("<t(?:\\s[^>]*)?>(.*?)</t>", in: item) {
                    text += LogbookXML.unescape(LogbookXML.substring(item, textMatch.range(at: 1)))
                }
                shared.append(text)
            }
        }

        func cellXML(_ ref: String) -> String? {
            let pattern = "<c r=\"\(ref)\"(?:\\s[^>]*)?/>|<c r=\"\(ref)\"(?:\\s[^>]*)?>.*?</c>"
            guard let match = LogbookXML.firstMatch(pattern, in: sheetXML) else { return nil }
            return LogbookXML.substring(sheetXML, match.range)
        }
        func stringValue(_ ref: String) -> String {
            guard let cell = cellXML(ref) else { return "" }
            let type = LogbookXML.attrValue(openingTag(cell), "t") ?? ""
            if type == "s", let value = numericCellValue(sheetXML, ref: ref) {
                let index = Int(value)
                return shared.indices.contains(index) ? shared[index] : ""
            }
            var text = ""
            for textMatch in LogbookXML.allMatches("<t(?:\\s[^>]*)?>(.*?)</t>", in: cell) {
                text += LogbookXML.unescape(LogbookXML.substring(cell, textMatch.range(at: 1)))
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func kmValue(_ ref: String) -> Int? {
            guard let value = numericCellValue(sheetXML, ref: ref) else { return nil }
            return Int(value.rounded())
        }

        var rows: [WorkbookDayRow] = []
        for day in 1...daysInMonth(year: year, month: month) {
            let rowNumber = day + 3
            guard dayRowHasContent(sheetXML, rowNumber: rowNumber) else { continue }
            let clients = ["D", "E", "F"].map { stringValue("\($0)\(rowNumber)") }
                .filter { !$0.isEmpty }
            rows.append(WorkbookDayRow(
                day: day,
                departure: stringValue("C\(rowNumber)"),
                clients: clients,
                clientKm: kmValue("G\(rowNumber)"),
                destName: stringValue("I\(rowNumber)"),
                destKm: kmValue("J\(rowNumber)")))
        }
        return rows
    }

    private enum CellValue {
        case blank
        case number(Int)
        case sharedString(Int)
        case formula(cached: Int, fallback: String)
    }

    private static func stringCell(_ string: String, sharedStrings: inout LogbookSharedStrings) -> CellValue {
        if string.isEmpty {
            return .blank
        }
        return .sharedString(sharedStrings.index(for: string))
    }

    private static func fillSheet(_ xml: String, year: Int, month: Int, rows: [WorkbookDayRow],
                                  preserveExisting: Bool,
                                  sharedStrings: inout LogbookSharedStrings) -> String {
        var result = xml
        let dayCount = daysInMonth(year: year, month: month)

        // 같은 날짜가 여러 번 오면 마지막 행을 쓴다. 없는 날짜는 무시한다.
        var byDay: [Int: WorkbookDayRow] = [:]
        for row in rows where row.day >= 1 && row.day <= dayCount {
            byDay[row.day] = row
        }

        var totalKm = 0
        var filledDayCount = 0
        for day in 1...31 {
            let rowNumber = day + 3
            let row = byDay[day]

            // 이미 값이 적힌 날짜 행은 수동 입력 셀을 보존하고 비어 있는 칸만 채운다.
            // 예: 출발지·거래처만 수동 입력된 행에 거리·최종도착지를 채워 넣는다.
            if preserveExisting && dayRowHasContent(result, rowNumber: rowNumber) {
                if day <= dayCount {
                    filledDayCount += 1
                }
                if let row, day <= dayCount {
                    if !cellHasContent(result, ref: "C\(rowNumber)"), !row.departure.isEmpty {
                        result = setCell(result, ref: "C\(rowNumber)",
                                         value: stringCell(row.departure, sharedStrings: &sharedStrings))
                    }
                    // 거래처 칸에 이미 수동 입력이 있으면 거래처는 건드리지 않는다.
                    let clientColumns = ["D", "E", "F"]
                    if !clientColumns.contains(where: { cellHasContent(result, ref: "\($0)\(rowNumber)") }) {
                        for columnIndex in 0..<3 where columnIndex < row.clients.count {
                            let clientName = row.clients[columnIndex]
                            if !clientName.isEmpty {
                                result = setCell(result, ref: "\(clientColumns[columnIndex])\(rowNumber)",
                                                 value: stringCell(clientName, sharedStrings: &sharedStrings))
                            }
                        }
                    }
                    if let clientKm = row.clientKm, clientKm > 0,
                       (numericCellValue(result, ref: "G\(rowNumber)") ?? 0) == 0 {
                        result = setCell(result, ref: "G\(rowNumber)", value: .number(clientKm))
                    }
                    if !cellHasContent(result, ref: "I\(rowNumber)"), !row.destName.isEmpty {
                        result = setCell(result, ref: "I\(rowNumber)",
                                         value: stringCell(row.destName, sharedStrings: &sharedStrings))
                    }
                    if let destKm = row.destKm, destKm > 0,
                       (numericCellValue(result, ref: "J\(rowNumber)") ?? 0) == 0 {
                        result = setCell(result, ref: "J\(rowNumber)", value: .number(destKm))
                    }
                }
                let existingClientKm = numericCellValue(result, ref: "G\(rowNumber)") ?? 0
                let existingDestKm = numericCellValue(result, ref: "J\(rowNumber)") ?? 0
                let rowTotal = Int((existingClientKm + existingDestKm).rounded())
                totalKm += rowTotal
                result = setCell(result, ref: "L\(rowNumber)",
                                 value: .formula(cached: rowTotal, fallback: "G\(rowNumber)+J\(rowNumber)"))
                result = setRowHeight(result, rowNumber: rowNumber, height: outingRowHeight)
                continue
            }
            if row != nil, day <= dayCount {
                filledDayCount += 1
            }

            if day <= dayCount {
                let serial = excelSerial(year: year, month: month, day: day)
                result = setCell(result, ref: "A\(rowNumber)", value: .number(serial))
                result = setCell(result, ref: "B\(rowNumber)", value: stringCell(weekdayName(serial: serial), sharedStrings: &sharedStrings))
            } else {
                result = setCell(result, ref: "A\(rowNumber)", value: .blank)
                result = setCell(result, ref: "B\(rowNumber)", value: .blank)
            }

            result = setCell(result, ref: "C\(rowNumber)", value: stringCell(row?.departure ?? "", sharedStrings: &sharedStrings))

            let clientColumns = ["D", "E", "F"]
            for columnIndex in 0..<3 {
                var clientName = ""
                if let row = row, columnIndex < row.clients.count {
                    clientName = row.clients[columnIndex]
                }
                result = setCell(result, ref: "\(clientColumns[columnIndex])\(rowNumber)", value: stringCell(clientName, sharedStrings: &sharedStrings))
            }

            if let clientKm = row?.clientKm {
                result = setCell(result, ref: "G\(rowNumber)", value: .number(clientKm))
            } else {
                result = setCell(result, ref: "G\(rowNumber)", value: .blank)
            }
            result = setCell(result, ref: "H\(rowNumber)", value: .blank)

            result = setCell(result, ref: "I\(rowNumber)", value: stringCell(row?.destName ?? "", sharedStrings: &sharedStrings))

            if let destKm = row?.destKm {
                result = setCell(result, ref: "J\(rowNumber)", value: .number(destKm))
            } else {
                result = setCell(result, ref: "J\(rowNumber)", value: .blank)
            }
            result = setCell(result, ref: "K\(rowNumber)", value: .blank)

            // L/M 수식은 기존 것을 그대로 두고 캐시값만 새 값으로 바꾼다.
            let rowTotal = (row?.clientKm ?? 0) + (row?.destKm ?? 0)
            totalKm += rowTotal
            result = setCell(result, ref: "L\(rowNumber)", value: .formula(cached: rowTotal, fallback: "G\(rowNumber)+J\(rowNumber)"))
            result = setCell(result, ref: "M\(rowNumber)", value: .formula(cached: 0, fallback: "H\(rowNumber)+K\(rowNumber)"))

            // 외근 값(C~K)이 있는 날은 행 높이 24.75, 비어 있는 날은 13.5.
            let height = dayRowHasContent(result, rowNumber: rowNumber) ? outingRowHeight : emptyRowHeight
            result = setRowHeight(result, rowNumber: rowNumber, height: height)
        }

        // 제목(A1)과 총 외근횟수(B36, B36:D36 병합 셀의 문자열).
        let title = "\(year)'  \(month) 월 차  량  운  행  일  지"
        result = setCell(result, ref: "A1", value: stringCell(title, sharedStrings: &sharedStrings))
        result = setCell(result, ref: "B36", value: stringCell("총 외근횟수: \(filledDayCount)", sharedStrings: &sharedStrings))

        // 합계/지원유류대 수식은 건드리지 않고, 알려진 수식일 때만 캐시값을 맞춘다.
        result = updateCachedValue(result, ref: "L35", expectedFormula: "SUM(L4:L34)", cached: totalKm)
        result = updateCachedValue(result, ref: "M35", expectedFormula: "SUM(M4:M34)", cached: 0)
        if let efficiency = numericCellValue(result, ref: "L36"),
           let fuelPrice = numericCellValue(result, ref: "L37"),
           efficiency != 0 {
            let support = Int((Double(totalKm) / efficiency * fuelPrice / 10.0).rounded()) * 10
            result = updateCachedValue(result, ref: "L38", expectedFormula: "ROUND(L35/L36*L37,-1)", cached: support)
            result = updateCachedValue(result, ref: "M38", expectedFormula: "ROUND(M35/L36*L37,-1)", cached: 0)
        }

        return result
    }

    private static let outingRowHeight = "24.75"
    private static let emptyRowHeight = "13.5"

    /// 날짜 행(`<row r="...">`)의 높이(`ht`)와 사용자 지정 높이 플래그를 맞춘다.
    private static func setRowHeight(_ xml: String, rowNumber: Int, height: String) -> String {
        let pattern = "<row r=\"\(rowNumber)\"(?:\\s[^>]*)?/?>"
        guard let match = LogbookXML.firstMatch(pattern, in: xml) else {
            return xml
        }
        var tag = LogbookXML.substring(xml, match.range)
        tag = LogbookXML.setAttr(tag, "ht", height)
        tag = LogbookXML.setAttr(tag, "customHeight", "1")
        return LogbookXML.replacing(xml, range: match.range, with: tag)
    }

    /// 셀 하나에 이미 값이 적혀 있는지 본다.
    private static func cellHasContent(_ xml: String, ref: String) -> Bool {
        let pattern = "<c r=\"\(ref)\"(?:\\s[^>]*)?/>|<c r=\"\(ref)\"(?:\\s[^>]*)?>.*?</c>"
        guard let match = LogbookXML.firstMatch(pattern, in: xml) else { return false }
        let cell = LogbookXML.substring(xml, match.range)
        for textMatch in LogbookXML.allMatches("<t(?:\\s[^>]*)?>(.*?)</t>", in: cell) {
            let text = LogbookXML.unescape(LogbookXML.substring(cell, textMatch.range(at: 1)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return true }
        }
        if let valueMatch = LogbookXML.firstMatch("<v>([^<]*)</v>", in: cell) {
            let value = LogbookXML.substring(cell, valueMatch.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return true }
        }
        return false
    }

    /// 날짜 행의 입력 칸(C~K, 수식 칸 L/M 제외)에 이미 값이 적혀 있는지 본다.
    private static func dayRowHasContent(_ xml: String, rowNumber: Int) -> Bool {
        let columns = ["C", "D", "E", "F", "G", "H", "I", "J", "K"]
        return columns.contains { cellHasContent(xml, ref: "\($0)\(rowNumber)") }
    }

    /// 셀 하나를 교체한다. 기존 셀의 스타일(`s`) 속성과 수식 요소는 유지한다.
    private static func setCell(_ xml: String, ref: String, value: CellValue) -> String {
        let pattern = "<c r=\"\(ref)\"(?:\\s[^>]*)?/>|<c r=\"\(ref)\"(?:\\s[^>]*)?>.*?</c>"
        if let match = LogbookXML.firstMatch(pattern, in: xml) {
            let oldCell = LogbookXML.substring(xml, match.range)
            let newCell = buildCell(ref: ref, style: LogbookXML.attrValue(openingTag(oldCell), "s"), oldCell: oldCell, value: value)
            return LogbookXML.replacing(xml, range: match.range, with: newCell)
        }
        // 셀이 없으면 행 안의 열 순서에 맞는 자리에 새로 넣는다(스타일은 없음).
        let newCell = buildCell(ref: ref, style: nil, oldCell: nil, value: value)
        return insertCell(xml, ref: ref, cellXML: newCell)
    }

    private static func buildCell(ref: String, style: String?, oldCell: String?, value: CellValue) -> String {
        let styleAttr = style.map({ " s=\"\(LogbookXML.escapeAttr($0))\"" }) ?? ""
        switch value {
        case .blank:
            return "<c r=\"\(ref)\"\(styleAttr)/>"
        case .number(let number):
            return "<c r=\"\(ref)\"\(styleAttr)><v>\(number)</v></c>"
        case .sharedString(let index):
            return "<c r=\"\(ref)\"\(styleAttr) t=\"s\"><v>\(index)</v></c>"
        case .formula(let cached, let fallback):
            var formula = "<f>\(fallback)</f>"
            if let oldCell = oldCell,
               let match = LogbookXML.firstMatch("<f(?:\\s[^>]*)?/>|<f(?:\\s[^>]*)?>.*?</f>", in: oldCell) {
                formula = LogbookXML.substring(oldCell, match.range)
            }
            return "<c r=\"\(ref)\"\(styleAttr)>\(formula)<v>\(cached)</v></c>"
        }
    }

    private static func insertCell(_ xml: String, ref: String, cellXML: String) -> String {
        guard let (column, rowNumber) = parseCellRef(ref) else {
            return xml
        }
        let rowPattern = "<row r=\"\(rowNumber)\"(?:\\s[^>]*)?/>|<row r=\"\(rowNumber)\"(?:\\s[^>]*)?>.*?</row>"
        if let match = LogbookXML.firstMatch(rowPattern, in: xml) {
            let rowXML = LogbookXML.substring(xml, match.range)
            if rowXML.hasSuffix("/>") {
                let opened = String(rowXML.dropLast(2)) + ">" + cellXML + "</row>"
                return LogbookXML.replacing(xml, range: match.range, with: opened)
            }
            // 열 순서가 더 큰 첫 셀 앞에 넣는다.
            for cellMatch in LogbookXML.allMatches("<c r=\"([A-Z]+)[0-9]+\"", in: rowXML) {
                let letters = LogbookXML.substring(rowXML, cellMatch.range(at: 1))
                if columnIndex(letters) > column {
                    let insertRange = NSRange(location: match.range.location + cellMatch.range.location, length: 0)
                    return LogbookXML.replacing(xml, range: insertRange, with: cellXML)
                }
            }
            let insertRange = NSRange(location: match.range.location + match.range.length - "</row>".count, length: 0)
            return LogbookXML.replacing(xml, range: insertRange, with: cellXML)
        }
        // 행 자체가 없으면 sheetData 안에 행 순서에 맞게 넣는다.
        let newRow = "<row r=\"\(rowNumber)\">\(cellXML)</row>"
        for rowMatch in LogbookXML.allMatches("<row r=\"([0-9]+)\"", in: xml) {
            if let existing = Int(LogbookXML.substring(xml, rowMatch.range(at: 1))), existing > rowNumber {
                let insertRange = NSRange(location: rowMatch.range.location, length: 0)
                return LogbookXML.replacing(xml, range: insertRange, with: newRow)
            }
        }
        return insertBeforeClosing(xml, closing: "</sheetData>", insertion: newRow)
    }

    private static func updateCachedValue(_ xml: String, ref: String, expectedFormula: String, cached: Int) -> String {
        let pattern = "<c r=\"\(ref)\"(?:\\s[^>]*)?/>|<c r=\"\(ref)\"(?:\\s[^>]*)?>.*?</c>"
        guard let match = LogbookXML.firstMatch(pattern, in: xml) else {
            return xml
        }
        let cell = LogbookXML.substring(xml, match.range)
        guard let formulaMatch = LogbookXML.firstMatch("<f(?:\\s[^>]*)?>([^<]*)</f>", in: cell) else {
            return xml
        }
        let formula = LogbookXML.substring(cell, formulaMatch.range(at: 1))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard formula == expectedFormula else {
            return xml
        }
        return setCell(xml, ref: ref, value: .formula(cached: cached, fallback: expectedFormula))
    }

    private static func numericCellValue(_ xml: String, ref: String) -> Double? {
        let pattern = "<c r=\"\(ref)\"(?:\\s[^>]*)?>.*?</c>"
        guard let match = LogbookXML.firstMatch(pattern, in: xml) else {
            return nil
        }
        let cell = LogbookXML.substring(xml, match.range)
        guard let valueMatch = LogbookXML.firstMatch("<v>([^<]*)</v>", in: cell) else {
            return nil
        }
        return Double(LogbookXML.substring(cell, valueMatch.range(at: 1)))
    }

    private static func openingTag(_ xml: String) -> String {
        if let end = xml.firstIndex(of: ">") {
            return String(xml[...end])
        }
        return xml
    }

    private static func parseCellRef(_ ref: String) -> (column: Int, row: Int)? {
        var letters = ""
        var digits = ""
        for character in ref {
            if character.isLetter {
                letters.append(character)
            } else if character.isNumber {
                digits.append(character)
            }
        }
        guard let row = Int(digits), !letters.isEmpty else {
            return nil
        }
        return (columnIndex(letters), row)
    }

    private static func columnIndex(_ letters: String) -> Int {
        var value = 0
        for scalar in letters.unicodeScalars {
            value = value * 26 + Int(scalar.value) - 64
        }
        return value
    }

    // MARK: - workbook.xml / 관계 정보

    private struct SheetInfo {
        var name: String
        var sheetId: String
        var rid: String
        var attrs: [(String, String)]
        var parsedYear: Int?
        var parsedMonth: Int?
    }

    private static func parseSheets(_ workbookXML: String) throws -> [SheetInfo] {
        guard let section = LogbookXML.firstMatch("<sheets>(.*?)</sheets>", in: workbookXML) else {
            throw LogbookWorkbookError.invalidTemplate("workbook.xml에 sheets가 없습니다.")
        }
        let inner = LogbookXML.substring(workbookXML, section.range(at: 1))
        var sheets: [SheetInfo] = []
        for match in LogbookXML.allMatches("<sheet\\s[^>]*/>", in: inner) {
            let tag = LogbookXML.substring(inner, match.range)
            let attrs = LogbookXML.parseAttrs(tag)
            var name = ""
            var sheetId = ""
            var rid = ""
            for (key, value) in attrs {
                if key == "name" { name = value }
                if key == "sheetId" { sheetId = value }
                if key == "r:id" { rid = value }
            }
            let yearMonth = parseSheetYearMonth(name)
            sheets.append(SheetInfo(name: name, sheetId: sheetId, rid: rid, attrs: attrs,
                                    parsedYear: yearMonth?.0, parsedMonth: yearMonth?.1))
        }
        return sheets
    }

    /// "26' 10월" → (2026, 10). "26' 12월 초안"처럼 뒤에 설명이 붙은 시트도 같은 달로 본다.
    /// 연도 없는 "10월"은 템플릿 관례대로 2021년으로 본다.
    private static func parseSheetYearMonth(_ name: String) -> (Int, Int)? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let monthMark = trimmed.range(of: "월") else {
            return nil
        }
        let body = String(trimmed[..<monthMark.lowerBound])
        if let apostrophe = body.firstIndex(of: "'") {
            let yearPart = String(body[..<apostrophe]).trimmingCharacters(in: .whitespaces)
            let monthPart = String(body[body.index(after: apostrophe)...]).trimmingCharacters(in: .whitespaces)
            if let shortYear = Int(yearPart), let month = Int(monthPart), (1...12).contains(month) {
                return (2000 + shortYear, month)
            }
            return nil
        }
        if let month = Int(body.trimmingCharacters(in: .whitespaces)), (1...12).contains(month) {
            return (2021, month)
        }
        return nil
    }

    private static func sheetName(year: Int, month: Int) -> String {
        let shortYear = year % 100
        let padded = shortYear < 10 ? "0\(shortYear)" : "\(shortYear)"
        return "\(padded)' \(month)월"
    }

    private static func parseRelationships(_ relsXML: String) -> [String: String] {
        var map: [String: String] = [:]
        for match in LogbookXML.allMatches("<Relationship\\s[^>]*/>", in: relsXML) {
            let tag = LogbookXML.substring(relsXML, match.range)
            if let id = LogbookXML.attrValue(tag, "Id"), let target = LogbookXML.attrValue(tag, "Target") {
                map[id] = target
            }
        }
        return map
    }

    private static func normalizedPartPath(_ target: String) -> String {
        var path = target
        if path.hasPrefix("/") {
            path = String(path.dropFirst())
            return path
        }
        if path.hasPrefix("./") {
            path = String(path.dropFirst(2))
        }
        if path.hasPrefix("xl/") {
            return path
        }
        return "xl/" + path
    }

    private static func sheetFileNumber(_ entryName: String) -> Int? {
        guard let match = LogbookXML.firstMatch("^xl/worksheets/sheet([0-9]+)\\.xml$", in: entryName) else {
            return nil
        }
        return Int(LogbookXML.substring(entryName, match.range(at: 1)))
    }

    private static func relationshipNumber(_ rid: String) -> Int? {
        guard rid.hasPrefix("rId") else {
            return nil
        }
        return Int(String(rid.dropFirst(3)))
    }

    // MARK: - 시트 정리 (월별 파일에는 대상 월 시트 하나만)
    //
    // 등록된 양식은 월 시트를 여러 개 담을 수 있고,
    // 각 시트가 `<dimension ref="A1:M1048576"/>`라 시트 하나를 13×1,048,576 = 1,363만 셀로 센다.
    // 시트가 많으면 Google Sheets의 2,000만 셀 한도를 넘기므로, 월별 파일에는
    // 대상 월 시트 하나만 남기고 나머지 시트와 그에 딸린 파트를 모두 지운다.

    /// 파트의 `_rels` 경로. `xl/worksheets/sheet70.xml` → `xl/worksheets/_rels/sheet70.xml.rels`
    private static func relationshipsPath(for part: String) -> String {
        guard let slash = part.range(of: "/", options: .backwards) else { return "" }
        let directory = String(part[..<slash.lowerBound])
        let file = String(part[slash.upperBound...])
        return "\(directory)/_rels/\(file).rels"
    }

    /// 기준 폴더(`xl/worksheets` 등)에서 본 상대 경로를 패키지 안 경로로 바꾼다.
    /// 예) baseDirectory `xl/worksheets`, target `../printerSettings/printerSettings68.bin`
    ///     → `xl/printerSettings/printerSettings68.bin`
    private static func resolvePartPath(baseDirectory: String, target: String) -> String {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        var components = baseDirectory.split(separator: "/").map(String.init)
        for piece in target.split(separator: "/").map(String.init) {
            if piece.isEmpty || piece == "." { continue }
            if piece == ".." {
                if !components.isEmpty { components.removeLast() }
                continue
            }
            components.append(piece)
        }
        return components.joined(separator: "/")
    }

    /// 남길 시트 하나를 기준으로 나머지 시트 파트·관계·프린터 설정·콘텐츠 형식·
    /// `docProps/app.xml`의 시트 목록을 정리한다.
    private static func pruneSheets(entries: inout [LogbookZipEntry],
                                    relsXML: inout String,
                                    contentTypesXML: inout String,
                                    keptSheet: SheetInfo,
                                    keptPath: String,
                                    allSheets: [SheetInfo],
                                    relMap: [String: String],
                                    namedRangeTitles: [String]) {
        func index(of name: String) -> Int? {
            entries.firstIndex(where: { $0.name == name })
        }
        func text(of name: String) -> String? {
            guard let index = index(of: name) else { return nil }
            return String(data: entries[index].data, encoding: .utf8)
        }

        // 남길 시트가 쓰는 프린터 설정은 남긴다.
        let keptRelsPath = relationshipsPath(for: keptPath)
        var keptPrinterPaths = Set<String>()
        if let keptRels = text(of: keptRelsPath) {
            for match in LogbookXML.allMatches("<Relationship\\s[^>]*/>", in: keptRels) {
                let tag = LogbookXML.substring(keptRels, match.range)
                if let target = LogbookXML.attrValue(tag, "Target") {
                    keptPrinterPaths.insert(
                        resolvePartPath(baseDirectory: "xl/worksheets", target: target))
                }
            }
        }

        var removed = Set<String>()
        for sheet in allSheets where sheet.rid != keptSheet.rid {
            // 복제해 새로 만든 시트는 relMap에 없다(지울 것도 없다).
            guard let target = relMap[sheet.rid] else { continue }
            let path = normalizedPartPath(target)
            guard path != keptPath else { continue }
            removed.insert(path)
            let relsPath = relationshipsPath(for: path)
            guard let rels = text(of: relsPath) else { continue }
            for match in LogbookXML.allMatches("<Relationship\\s[^>]*/>", in: rels) {
                let tag = LogbookXML.substring(rels, match.range)
                guard let target = LogbookXML.attrValue(tag, "Target") else { continue }
                let printerPath = resolvePartPath(baseDirectory: "xl/worksheets", target: target)
                if !keptPrinterPaths.contains(printerPath) { removed.insert(printerPath) }
            }
            removed.insert(relsPath)
        }

        entries.removeAll { removed.contains($0.name) }

        // [Content_Types].xml 에서 지운 파트의 Override를 뺀다.
        var partNames = Set<String>()
        for path in removed { partNames.insert("/" + path) }
        contentTypesXML = removeContentTypeOverrides(contentTypesXML, partNames: partNames)

        // workbook.xml.rels 에서 지운 시트의 관계를 뺀다(스타일·테마·sharedStrings는 남는다).
        let relationshipMatches = LogbookXML.allMatches("<Relationship\\s[^>]*/>", in: relsXML)
        for match in relationshipMatches.reversed() {
            let tag = LogbookXML.substring(relsXML, match.range)
            guard let target = LogbookXML.attrValue(tag, "Target") else { continue }
            let path = resolvePartPath(baseDirectory: "xl", target: target)
            if removed.contains(path) {
                relsXML = LogbookXML.replacing(relsXML, range: match.range, with: "")
            }
        }

        // docProps/app.xml 의 시트 목록도 남긴 시트 기준으로 다시 쓴다.
        // (70개 시트 이름이 남아 있으면 Excel이 문서 속성을 어긋난 것으로 본다)
        let parts: [String] = [keptSheet.name] + namedRangeTitles
        let titles = parts.map { "<vt:lpstr>\(LogbookXML.escapeText($0))</vt:lpstr>" }.joined()
        let headingPairs: String
        if namedRangeTitles.isEmpty {
            headingPairs = "<vt:variant><vt:lpstr>워크시트</vt:lpstr></vt:variant>"
                + "<vt:variant><vt:i4>1</vt:i4></vt:variant>"
        } else {
            headingPairs = "<vt:variant><vt:lpstr>워크시트</vt:lpstr></vt:variant>"
                + "<vt:variant><vt:i4>1</vt:i4></vt:variant>"
                + "<vt:variant><vt:lpstr>이름 지정된 범위</vt:lpstr></vt:variant>"
                + "<vt:variant><vt:i4>\(namedRangeTitles.count)</vt:i4></vt:variant>"
        }
        let vectorSize = namedRangeTitles.isEmpty ? 2 : 4
        let appXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\""
            + " xmlns:vt=\"http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes\">"
            + "<Application>Microsoft Excel</Application><DocSecurity>0</DocSecurity>"
            + "<ScaleCrop>false</ScaleCrop>"
            + "<HeadingPairs><vt:vector size=\"\(vectorSize)\" baseType=\"variant\">"
            + headingPairs + "</vt:vector></HeadingPairs>"
            + "<TitlesOfParts><vt:vector size=\"\(parts.count)\" baseType=\"lpstr\">"
            + titles + "</vt:vector></TitlesOfParts></Properties>"
        if let appIndex = index(of: "docProps/app.xml") {
            entries[appIndex].data = Data(appXML.utf8)
        }
    }

    /// 남길 시트의 정의된 이름(인쇄 영역 등) 제목. `docProps/app.xml`에 넣는다.
    private static func keptDefinedNameTitles(_ workbookXML: String, localSheetId: Int?,
                                              sheetName: String) -> [String] {
        guard let localSheetId,
              let section = LogbookXML.firstMatch("<definedNames>.*?</definedNames>", in: workbookXML) else {
            return []
        }
        let inner = LogbookXML.substring(workbookXML, section.range)
        let quoted = "'" + sheetName.replacingOccurrences(of: "'", with: "''") + "'"
        var titles: [String] = []
        for match in LogbookXML.allMatches("<definedName\\s[^>]*>.*?</definedName>", in: inner) {
            let tag = LogbookXML.substring(inner, match.range)
            guard let local = LogbookXML.attrValue(tag, "localSheetId"), Int(local) == localSheetId,
                  let name = LogbookXML.attrValue(tag, "name") else { continue }
            titles.append("\(quoted)!\(name.replacingOccurrences(of: "_xlnm.", with: ""))")
        }
        return titles
    }

    /// 시트 하나만 남긴 `workbook.xml`. 시트 목록·보기 위치·정의된 이름·재계산 설정을 맞춘다.
    private static func singleSheetWorkbook(_ workbookXML: String, sheet: SheetInfo,
                                            keepLocalSheetId: Int?) -> String {
        var result = workbookXML

        var sheetTag = "<sheet"
        for (key, value) in sheet.attrs where key != "state" {
            sheetTag += " \(key)=\"\(LogbookXML.escapeAttr(value))\""
        }
        sheetTag += "/>"
        if let section = LogbookXML.firstMatch("<sheets>.*?</sheets>", in: result) {
            result = LogbookXML.replacing(result, range: section.range,
                                          with: "<sheets>\(sheetTag)</sheets>")
        }

        if let view = LogbookXML.firstMatch("<workbookView\\s[^>]*/>", in: result) {
            var tag = LogbookXML.substring(result, view.range)
            tag = LogbookXML.setAttr(tag, "firstSheet", "0")
            tag = LogbookXML.setAttr(tag, "activeTab", "0")
            result = LogbookXML.replacing(result, range: view.range, with: tag)
        }

        if let section = LogbookXML.firstMatch("<definedNames>.*?</definedNames>", in: result) {
            let inner = LogbookXML.substring(result, section.range)
            var kept: [String] = []
            for match in LogbookXML.allMatches("<definedName\\s[^>]*>.*?</definedName>|<definedName\\s[^>]*/>",
                                               in: inner) {
                let tag = LogbookXML.substring(inner, match.range)
                if let local = LogbookXML.attrValue(tag, "localSheetId") {
                    guard let keepLocalSheetId, Int(local) == keepLocalSheetId else { continue }
                    kept.append(LogbookXML.setAttr(tag, "localSheetId", "0"))
                } else {
                    kept.append(tag)
                }
            }
            let replacement = kept.isEmpty ? "" : "<definedNames>\(kept.joined())</definedNames>"
            result = LogbookXML.replacing(result, range: section.range, with: replacement)
        }

        if let calc = LogbookXML.firstMatch("<calcPr(?:\\s[^>]*)?/>", in: result) {
            let tag = LogbookXML.setAttr(LogbookXML.substring(result, calc.range),
                                         "fullCalcOnLoad", "1")
            result = LogbookXML.replacing(result, range: calc.range, with: tag)
        } else {
            result = insertBeforeClosing(result, closing: "</workbook>",
                                         insertion: "<calcPr fullCalcOnLoad=\"1\"/>")
        }

        return result
    }

    /// 남긴 시트 하나만 있는 파일의 `sharedStrings` 참조 수(`count`)와 고유 문자열 수
    /// (`uniqueCount`)를 실제 값으로 맞춘다. 템플릿의 값은 70개 시트 기준이라 그대로 두면
    /// 시트를 하나만 남긴 파일에서 참조 수가 실제보다 훨씬 크게 남는다.
    private static func finalizeSharedStringCount(entries: inout [LogbookZipEntry],
                                                  sheetXML: String) {
        guard let index = entries.firstIndex(where: { $0.name == "xl/sharedStrings.xml" }),
              let xml = String(data: entries[index].data, encoding: .utf8) else { return }
        let references = LogbookXML.allMatches("<c\\s[^>]*t=\"s\"", in: sheetXML).count
        let unique = LogbookXML.allMatches("<si(?:\\s[^>]*)?>", in: xml).count
        var result = xml
        if let match = LogbookXML.firstMatch("<sst(?:\\s[^>]*)?>", in: result) {
            var tag = LogbookXML.substring(result, match.range)
            tag = LogbookXML.setAttr(tag, "count", String(references))
            tag = LogbookXML.setAttr(tag, "uniqueCount", String(unique))
            result = LogbookXML.replacing(result, range: match.range, with: tag)
        }
        entries[index].data = Data(result.utf8)
    }

    /// 남긴 시트가 실제로 참조하는 문자열만 남기고 `sharedStrings.xml`을 다시 쓴다.
    /// 셀의 문자열 인덱스(`t="s"`)도 새 순서로 맞춘다. 직전 달 파일을 양식으로 이어 쓸 때
    /// 이전 달의 일자별 내용이 파일 안에 남지 않게 하려고 쓴다.
    private static func pruneSharedStrings(entries: inout [LogbookZipEntry], sheetXML: String) -> String {
        guard let ssIndex = entries.firstIndex(where: { $0.name == "xl/sharedStrings.xml" }),
              let ssXML = String(data: entries[ssIndex].data, encoding: .utf8) else { return sheetXML }
        let itemMatches = LogbookXML.allMatches("<si>.*?</si>", in: ssXML)
        guard let firstItem = itemMatches.first, let lastItem = itemMatches.last else { return sheetXML }
        let items = itemMatches.map { LogbookXML.substring(ssXML, $0.range) }

        var newIndexByOld: [Int: Int] = [:]
        var keptItems: [String] = []
        var replacements: [(range: NSRange, text: String)] = []
        for match in LogbookXML.allMatches("<c\\s[^>]*\\bt=\"s\"[^>]*>\\s*<v>\\s*([0-9]+)\\s*</v>\\s*</c>",
                                            in: sheetXML) {
            let cell = LogbookXML.substring(sheetXML, match.range)
            guard let old = Int(LogbookXML.substring(sheetXML, match.range(at: 1))),
                  items.indices.contains(old),
                  let valueMatch = LogbookXML.firstMatch("<v>\\s*([0-9]+)\\s*</v>", in: cell) else { continue }
            let newIndex: Int
            if let mapped = newIndexByOld[old] {
                newIndex = mapped
            } else {
                newIndex = keptItems.count
                newIndexByOld[old] = newIndex
                keptItems.append(items[old])
            }
            let newCell = LogbookXML.replacing(cell, range: valueMatch.range,
                                              with: "<v>\(newIndex)</v>")
            replacements.append((match.range, newCell))
        }

        var result = sheetXML
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            result = LogbookXML.replacing(result, range: replacement.range, with: replacement.text)
        }

        let nsXML = ssXML as NSString
        var header = nsXML.substring(with: NSRange(location: 0, length: firstItem.range.location))
        let footer = nsXML.substring(with: NSRange(location: lastItem.range.upperBound,
                                                   length: nsXML.length - lastItem.range.upperBound))
        if let sst = LogbookXML.firstMatch("<sst(?:\\s[^>]*)?>", in: header) {
            var tag = LogbookXML.substring(header, sst.range)
            tag = LogbookXML.setAttr(tag, "count", String(replacements.count))
            tag = LogbookXML.setAttr(tag, "uniqueCount", String(keptItems.count))
            header = LogbookXML.replacing(header, range: sst.range, with: tag)
        }
        entries[ssIndex].data = Data((header + keptItems.joined() + footer).utf8)
        return result
    }

    /// 실제 내용이 없는 아주 먼 행을 지우고 `<dimension>`을 실제 사용 범위로 바꾼다.
    ///
    /// 템플릿 시트에는 `r="1048576"` 행에 값 하나가 남아 있어, 지우지 않으면 Excel과
    /// Google Sheets가 시트 범위를 104만 행으로 잡는다.
    private static func normalizeSheetRange(_ xml: String) -> String {
        /// 이보다 아래 행은 사용하지 않는 것으로 본다(실제 데이터는 4~40행).
        let staleRowLimit = 1000
        /// 시트 범위를 이보다 작게 줄이지는 않는다(인쇄 영역·서식 여유).
        let minimumRows = 45

        var result = xml
        var maxRow = 0
        var dropRanges: [NSRange] = []
        let rowMatches = LogbookXML.allMatches(
            "<row r=\"([0-9]+)\"[^>]*/>|<row r=\"([0-9]+)\"[^>]*>.*?</row>", in: result)
        for match in rowMatches {
            let group = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            guard group.location != NSNotFound,
                  let rowNumber = Int(LogbookXML.substring(result, group)) else { continue }
            if rowNumber > staleRowLimit {
                dropRanges.append(match.range)
                continue
            }
            maxRow = max(maxRow, rowNumber)
        }
        for range in dropRanges.reversed() {
            result = LogbookXML.replacing(result, range: range, with: "")
        }

        var maxColumn = 0
        for match in LogbookXML.allMatches("<c r=\"([A-Z]+)[0-9]+\"", in: result) {
            maxColumn = max(maxColumn, columnIndex(LogbookXML.substring(result, match.range(at: 1))))
        }
        let dimension = "A1:\(columnLetters(max(maxColumn, 13)))\(max(maxRow, minimumRows))"
        if let match = LogbookXML.firstMatch("<dimension ref=\"[^\"]*\"/>", in: result) {
            result = LogbookXML.replacing(result, range: match.range, with: "<dimension ref=\"\(dimension)\"/>")
        } else if let open = LogbookXML.firstMatch("<worksheet\\s[^>]*>", in: result) {
            let range = NSRange(location: open.range.upperBound, length: 0)
            result = LogbookXML.replacing(result, range: range, with: "<dimension ref=\"\(dimension)\"/>")
        }
        return result
    }

    /// 열 번호(1부터)를 열 이름으로. 13 → M, 27 → AA.
    private static func columnLetters(_ index: Int) -> String {
        var value = max(1, index)
        var letters = ""
        while value > 0 {
            let remainder = (value - 1) % 26
            letters = String(UnicodeScalar(UInt8(65 + remainder))) + letters
            value = (value - 1) / 26
        }
        return letters
    }

    /// `[Content_Types].xml`에서 지운 파트의 Override를 뺀다.
    private static func removeContentTypeOverrides(_ contentTypesXML: String,
                                                   partNames: Set<String>) -> String {
        guard !partNames.isEmpty else { return contentTypesXML }
        var result = contentTypesXML
        let matches = LogbookXML.allMatches("<Override\\s[^>]*/>", in: result)
        for match in matches.reversed() {
            let tag = LogbookXML.substring(result, match.range)
            if let part = LogbookXML.attrValue(tag, "PartName"), partNames.contains(part) {
                result = LogbookXML.replacing(result, range: match.range, with: "")
            }
        }
        return result
    }

    private static func setTabSelected(_ sheetXML: String, selected: Bool) -> String {
        guard let match = LogbookXML.firstMatch("<sheetView\\s[^>]*>", in: sheetXML) else {
            return sheetXML
        }
        var tag = LogbookXML.substring(sheetXML, match.range)
        if selected {
            tag = LogbookXML.setAttr(tag, "tabSelected", "1")
        } else {
            tag = LogbookXML.removeAttr(tag, "tabSelected")
        }
        return LogbookXML.replacing(sheetXML, range: match.range, with: tag)
    }

    private static func stripPageSetupRelationship(_ sheetXML: String) -> String {
        guard let match = LogbookXML.firstMatch("<pageSetup\\s[^>]*>", in: sheetXML) else {
            return sheetXML
        }
        let tag = LogbookXML.removeAttr(LogbookXML.substring(sheetXML, match.range), "r:id")
        return LogbookXML.replacing(sheetXML, range: match.range, with: tag)
    }

    private static func removeCalcChainRelationship(_ relsXML: String) -> String {
        var result = relsXML
        let matches = LogbookXML.allMatches("<Relationship\\s[^>]*/>", in: result)
        for match in matches.reversed() {
            let tag = LogbookXML.substring(result, match.range)
            if let target = LogbookXML.attrValue(tag, "Target"),
               target == "calcChain.xml" || target == "xl/calcChain.xml" || target == "/xl/calcChain.xml" {
                result = LogbookXML.replacing(result, range: match.range, with: "")
            }
        }
        return result
    }

    private static func removeCalcChainOverride(_ contentTypesXML: String) -> String {
        var result = contentTypesXML
        let matches = LogbookXML.allMatches("<Override\\s[^>]*/>", in: result)
        for match in matches.reversed() {
            let tag = LogbookXML.substring(result, match.range)
            if LogbookXML.attrValue(tag, "PartName") == "/xl/calcChain.xml" {
                result = LogbookXML.replacing(result, range: match.range, with: "")
            }
        }
        return result
    }

    private static func insertBeforeClosing(_ xml: String, closing: String, insertion: String) -> String {
        if let range = xml.range(of: closing) {
            var result = xml
            result.insert(contentsOf: insertion, at: range.lowerBound)
            return result
        }
        return xml + insertion
    }

    // MARK: - 날짜

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12:
            return 31
        case 4, 6, 9, 11:
            return 30
        default:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return isLeap ? 29 : 28
        }
    }

    /// 1899-12-30을 0으로 하는 Excel 일련번호.
    private static func excelSerial(year: Int, month: Int, day: Int) -> Int {
        return daysFromCivil(year: year, month: month, day: day)
            - daysFromCivil(year: 1899, month: 12, day: 30)
    }

    /// 1970-01-01을 0으로 하는 일수(Howard Hinnant의 civil 달력 알고리즘).
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        var adjustedYear = year
        if month <= 2 {
            adjustedYear -= 1
        }
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yearOfEra = adjustedYear - era * 400
        let monthPrime = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * monthPrime + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146097 + dayOfEra - 719468
    }

    private static func weekdayName(serial: Int) -> String {
        // 일련번호 46296(2026-10-01)이 목요일인 것을 기준으로 맞춘 표.
        let names = ["토", "일", "월", "화", "수", "목", "금"]
        return names[((serial % 7) + 7) % 7]
    }
}

// MARK: - sharedStrings

private struct LogbookSharedStrings {
    private var xml: String
    private var indexByString: [String: Int]
    private var uniqueCount: Int
    private var totalCount: Int
    private var dirty: Bool

    static func load(entries: inout [LogbookZipEntry], relsXML: inout String, contentTypesXML: inout String) throws -> LogbookSharedStrings {
        if let index = entries.firstIndex(where: { $0.name == "xl/sharedStrings.xml" }) {
            guard let xml = String(data: entries[index].data, encoding: .utf8) else {
                throw LogbookWorkbookError.invalidTemplate("sharedStrings.xml이 UTF-8이 아닙니다.")
            }
            var indexByString: [String: Int] = [:]
            var position = 0
            for match in LogbookXML.allMatches("<si>.*?</si>", in: xml) {
                let item = LogbookXML.substring(xml, match.range)
                var text = ""
                for textMatch in LogbookXML.allMatches("<t(?:\\s[^>]*)?>(.*?)</t>", in: item) {
                    text += LogbookXML.unescape(LogbookXML.substring(item, textMatch.range(at: 1)))
                }
                if indexByString[text] == nil {
                    indexByString[text] = position
                }
                position += 1
            }
            var totalCount = position
            var uniqueCount = position
            if let sst = LogbookXML.firstMatch("<sst(?:\\s[^>]*)?>", in: xml) {
                let tag = LogbookXML.substring(xml, sst.range)
                if let count = LogbookXML.attrValue(tag, "count"), let value = Int(count) {
                    totalCount = value
                }
                if let unique = LogbookXML.attrValue(tag, "uniqueCount"), let value = Int(unique) {
                    uniqueCount = max(value, position)
                }
            }
            return LogbookSharedStrings(xml: xml, indexByString: indexByString,
                                        uniqueCount: uniqueCount, totalCount: totalCount, dirty: false)
        }

        // sharedStrings가 없는 템플릿이면 새로 만들어 관계와 콘텐츠 형식을 등록한다.
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" count=\"0\" uniqueCount=\"0\"></sst>"
        entries.append(LogbookZipEntry(name: "xl/sharedStrings.xml", data: Data(xml.utf8)))

        var maxRid = 0
        for match in LogbookXML.allMatches("Id=\"rId([0-9]+)\"", in: relsXML) {
            if let value = Int(LogbookXML.substring(relsXML, match.range(at: 1))) {
                maxRid = max(maxRid, value)
            }
        }
        let relationship = "<Relationship Id=\"rId\(maxRid + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings\" Target=\"sharedStrings.xml\"/>"
        if let range = relsXML.range(of: "</Relationships>") {
            relsXML.insert(contentsOf: relationship, at: range.lowerBound)
        }
        let override = "<Override PartName=\"/xl/sharedStrings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml\"/>"
        if let range = contentTypesXML.range(of: "</Types>") {
            contentTypesXML.insert(contentsOf: override, at: range.lowerBound)
        }
        return LogbookSharedStrings(xml: xml, indexByString: [:], uniqueCount: 0, totalCount: 0, dirty: true)
    }

    mutating func index(for string: String) -> Int {
        if let existing = indexByString[string] {
            return existing
        }
        let index = uniqueCount
        uniqueCount += 1
        indexByString[string] = index
        let preserve = (string.hasPrefix(" ") || string.hasSuffix(" ")) ? " xml:space=\"preserve\"" : ""
        let item = "<si><t\(preserve)>\(LogbookXML.escapeText(string))</t></si>"
        if let range = xml.range(of: "</sst>") {
            xml.insert(contentsOf: item, at: range.lowerBound)
        } else {
            xml += item
        }
        dirty = true
        return index
    }

    func writeBack(entries: inout [LogbookZipEntry]) {
        guard dirty, let index = entries.firstIndex(where: { $0.name == "xl/sharedStrings.xml" }) else {
            return
        }
        var result = xml
        if let sst = LogbookXML.firstMatch("<sst(?:\\s[^>]*)?>", in: result) {
            var tag = LogbookXML.substring(result, sst.range)
            // count는 전체 참조 수라 교체 전후를 정확히 알 수 없어, 최소한
            // uniqueCount 이상으로만 맞춘다(Excel은 이 값을 검증하지 않는다).
            tag = LogbookXML.setAttr(tag, "count", String(max(totalCount, uniqueCount)))
            tag = LogbookXML.setAttr(tag, "uniqueCount", String(uniqueCount))
            result = LogbookXML.replacing(result, range: sst.range, with: tag)
        }
        entries[index].data = Data(result.utf8)
    }
}

// MARK: - XML 문자열 도구

private enum LogbookXML {

    static func firstMatch(_ pattern: String, in string: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        return regex.firstMatch(in: string, options: [], range: NSRange(location: 0, length: (string as NSString).length))
    }

    static func allMatches(_ pattern: String, in string: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        return regex.matches(in: string, options: [], range: NSRange(location: 0, length: (string as NSString).length))
    }

    static func substring(_ string: String, _ range: NSRange) -> String {
        return (string as NSString).substring(with: range)
    }

    static func replacing(_ string: String, range: NSRange, with replacement: String) -> String {
        let mutable = NSMutableString(string: string)
        mutable.replaceCharacters(in: range, with: replacement)
        return mutable as String
    }

    static func parseAttrs(_ tag: String) -> [(String, String)] {
        var attrs: [(String, String)] = []
        for match in allMatches("([A-Za-z_][A-Za-z0-9_:.\\-]*)=\"([^\"]*)\"", in: tag) {
            attrs.append((substring(tag, match.range(at: 1)), unescape(substring(tag, match.range(at: 2)))))
        }
        return attrs
    }

    static func attrValue(_ tag: String, _ name: String) -> String? {
        let pattern = "\\s\(NSRegularExpression.escapedPattern(for: name))=\"([^\"]*)\""
        guard let match = firstMatch(pattern, in: tag) else {
            return nil
        }
        return unescape(substring(tag, match.range(at: 1)))
    }

    static func setAttr(_ tag: String, _ name: String, _ value: String) -> String {
        let pattern = "\\s\(NSRegularExpression.escapedPattern(for: name))=\"[^\"]*\""
        if let match = firstMatch(pattern, in: tag) {
            return replacing(tag, range: match.range, with: " \(name)=\"\(escapeAttr(value))\"")
        }
        if tag.hasSuffix("/>") {
            return String(tag.dropLast(2)) + " \(name)=\"\(escapeAttr(value))\"/>"
        }
        if tag.hasSuffix(">") {
            return String(tag.dropLast()) + " \(name)=\"\(escapeAttr(value))\">"
        }
        return tag
    }

    static func removeAttr(_ tag: String, _ name: String) -> String {
        let pattern = "\\s\(NSRegularExpression.escapedPattern(for: name))=\"[^\"]*\""
        guard let match = firstMatch(pattern, in: tag) else {
            return tag
        }
        return replacing(tag, range: match.range, with: "")
    }

    static func escapeText(_ string: String) -> String {
        var result = ""
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x26: // &
                result += "&amp;"
            case 0x3C: // <
                result += "&lt;"
            case 0x3E: // >
                result += "&gt;"
            default:
                // XML 1.0에서 허용되지 않는 제어 문자는 버린다.
                if scalar.value >= 0x20 || scalar.value == 0x09 || scalar.value == 0x0A || scalar.value == 0x0D {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }

    static func escapeAttr(_ string: String) -> String {
        return escapeText(string).replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func unescape(_ string: String) -> String {
        var result = string
        result = result.replacingOccurrences(of: "&lt;", with: "<")
        result = result.replacingOccurrences(of: "&gt;", with: ">")
        result = result.replacingOccurrences(of: "&quot;", with: "\"")
        result = result.replacingOccurrences(of: "&apos;", with: "'")
        result = result.replacingOccurrences(of: "&amp;", with: "&")
        return result
    }
}

// MARK: - ZIP (읽기: stored/deflate, 쓰기: stored)

private struct LogbookZipEntry {
    var name: String
    var data: Data
}

private enum LogbookZip {

    static func read(_ data: Data) throws -> [LogbookZipEntry] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else {
            throw LogbookWorkbookError.invalidTemplate("파일이 너무 작습니다.")
        }

        var endRecord: Int? = nil
        let earliest = max(0, bytes.count - 22 - 65535)
        var position = bytes.count - 22
        while position >= earliest {
            if readU32(bytes, position) == 0x06054B50 {
                let commentLength = Int(readU16(bytes, position + 20))
                if position + 22 + commentLength == bytes.count {
                    endRecord = position
                    break
                }
            }
            position -= 1
        }
        guard let end = endRecord else {
            throw LogbookWorkbookError.invalidTemplate("ZIP 끝 레코드를 찾지 못했습니다.")
        }

        let entryCount = Int(readU16(bytes, end + 10))
        let directoryOffset = Int(readU32(bytes, end + 16))
        guard entryCount != 0xFFFF, directoryOffset != 0xFFFFFFFF else {
            throw LogbookWorkbookError.unsupported("ZIP64는 지원하지 않습니다.")
        }

        var entries: [LogbookZipEntry] = []
        var cursor = directoryOffset
        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count, readU32(bytes, cursor) == 0x02014B50 else {
                throw LogbookWorkbookError.invalidTemplate("ZIP 중앙 디렉터리가 깨졌습니다.")
            }
            let flags = readU16(bytes, cursor + 8)
            let method = readU16(bytes, cursor + 10)
            let expectedCRC = readU32(bytes, cursor + 16)
            let compressedSize = Int(readU32(bytes, cursor + 20))
            let uncompressedSize = Int(readU32(bytes, cursor + 24))
            let nameLength = Int(readU16(bytes, cursor + 28))
            let extraLength = Int(readU16(bytes, cursor + 30))
            let commentLength = Int(readU16(bytes, cursor + 32))
            let localOffset = Int(readU32(bytes, cursor + 42))

            guard cursor + 46 + nameLength <= bytes.count else {
                throw LogbookWorkbookError.invalidTemplate("ZIP 항목 이름이 잘렸습니다.")
            }
            let nameBytes = Array(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])
            let name = String(bytes: nameBytes, encoding: .utf8)
                ?? String(bytes: nameBytes, encoding: .isoLatin1)
                ?? ""

            guard flags & 0x0001 == 0 else {
                throw LogbookWorkbookError.unsupported("암호화된 ZIP 항목은 지원하지 않습니다.")
            }
            guard localOffset + 30 <= bytes.count, readU32(bytes, localOffset) == 0x04034B50 else {
                throw LogbookWorkbookError.invalidTemplate("\(name) 항목의 로컬 헤더가 깨졌습니다.")
            }
            let localNameLength = Int(readU16(bytes, localOffset + 26))
            let localExtraLength = Int(readU16(bytes, localOffset + 28))
            let dataStart = localOffset + 30 + localNameLength + localExtraLength
            guard dataStart + compressedSize <= bytes.count else {
                throw LogbookWorkbookError.invalidTemplate("\(name) 항목 데이터가 잘렸습니다.")
            }
            let compressed = Array(bytes[dataStart..<(dataStart + compressedSize)])

            let raw: [UInt8]
            switch method {
            case 0:
                raw = compressed
            case 8:
                raw = try LogbookInflate.decompress(compressed, expectedSize: uncompressedSize)
            default:
                throw LogbookWorkbookError.unsupported("ZIP 압축 방식 \(method)은 지원하지 않습니다.")
            }
            guard raw.count == uncompressedSize else {
                throw LogbookWorkbookError.invalidTemplate("\(name) 항목 크기가 맞지 않습니다.")
            }
            guard crc32(raw) == expectedCRC else {
                throw LogbookWorkbookError.invalidTemplate("\(name) 항목 CRC가 맞지 않습니다.")
            }
            entries.append(LogbookZipEntry(name: name, data: Data(raw)))
            cursor += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    static func write(_ entries: [LogbookZipEntry]) throws -> Data {
        guard entries.count < 0xFFFF else {
            throw LogbookWorkbookError.unsupported("ZIP 항목이 너무 많습니다.")
        }
        var output: [UInt8] = []
        var directory: [UInt8] = []

        for entry in entries {
            let nameBytes = [UInt8](entry.name.utf8)
            let dataBytes = [UInt8](entry.data)
            guard nameBytes.count < 0xFFFF, dataBytes.count < 0xFFFFFFFF, output.count < 0xFFFFFFFF else {
                throw LogbookWorkbookError.unsupported("ZIP64가 필요한 크기입니다.")
            }
            let crc = crc32(dataBytes)
            let localOffset = output.count

            appendU32(&output, 0x04034B50)
            appendU16(&output, 20)       // 필요한 버전
            appendU16(&output, 0x0800)   // 파일 이름 UTF-8
            appendU16(&output, 0)        // stored
            appendU16(&output, 0)        // 수정 시각
            appendU16(&output, 0x0021)   // 수정 날짜 1980-01-01
            appendU32(&output, crc)
            appendU32(&output, UInt32(dataBytes.count))
            appendU32(&output, UInt32(dataBytes.count))
            appendU16(&output, UInt16(nameBytes.count))
            appendU16(&output, 0)
            output.append(contentsOf: nameBytes)
            output.append(contentsOf: dataBytes)

            appendU32(&directory, 0x02014B50)
            appendU16(&directory, 20)    // 만든 버전
            appendU16(&directory, 20)
            appendU16(&directory, 0x0800)
            appendU16(&directory, 0)
            appendU16(&directory, 0)
            appendU16(&directory, 0x0021)
            appendU32(&directory, crc)
            appendU32(&directory, UInt32(dataBytes.count))
            appendU32(&directory, UInt32(dataBytes.count))
            appendU16(&directory, UInt16(nameBytes.count))
            appendU16(&directory, 0)     // extra
            appendU16(&directory, 0)     // comment
            appendU16(&directory, 0)     // 디스크 번호
            appendU16(&directory, 0)     // 내부 속성
            appendU32(&directory, 0)     // 외부 속성
            appendU32(&directory, UInt32(localOffset))
            directory.append(contentsOf: nameBytes)
        }

        let directoryOffset = output.count
        output.append(contentsOf: directory)
        appendU32(&output, 0x06054B50)
        appendU16(&output, 0)
        appendU16(&output, 0)
        appendU16(&output, UInt16(entries.count))
        appendU16(&output, UInt16(entries.count))
        appendU32(&output, UInt32(directory.count))
        appendU32(&output, UInt32(directoryOffset))
        appendU16(&output, 0)
        return Data(output)
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    private static let crcTable: [UInt32] = {
        var table: [UInt32] = []
        for value in 0..<256 {
            var crc = UInt32(value)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >> 1)) : (crc >> 1)
            }
            table.append(crc)
        }
        return table
    }()

    private static func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func appendU16(_ bytes: inout [UInt8], _ value: UInt16) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendU32(_ bytes: inout [UInt8], _ value: UInt32) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }
}

// MARK: - inflate (RFC 1951)

private struct LogbookBitReader {
    let bytes: [UInt8]
    var position = 0
    var bitBuffer: UInt32 = 0
    var bitCount = 0

    mutating func bits(_ count: Int) throws -> Int {
        while bitCount < count {
            guard position < bytes.count else {
                throw LogbookWorkbookError.invalidTemplate("deflate 데이터가 잘렸습니다.")
            }
            bitBuffer |= UInt32(bytes[position]) << UInt32(bitCount)
            position += 1
            bitCount += 8
        }
        let mask = (UInt32(1) << UInt32(count)) - 1
        let value = Int(bitBuffer & mask)
        bitBuffer >>= UInt32(count)
        bitCount -= count
        return value
    }

    mutating func alignToByte() {
        let drop = bitCount % 8
        if drop > 0 {
            bitBuffer >>= UInt32(drop)
            bitCount -= drop
        }
    }

    mutating func byte() throws -> UInt8 {
        if bitCount >= 8 {
            let value = UInt8(bitBuffer & 0xFF)
            bitBuffer >>= 8
            bitCount -= 8
            return value
        }
        guard position < bytes.count else {
            throw LogbookWorkbookError.invalidTemplate("deflate 데이터가 잘렸습니다.")
        }
        let value = bytes[position]
        position += 1
        return value
    }
}

private struct LogbookHuffman {
    private let counts: [Int]
    private let symbols: [Int]

    init(lengths: [Int]) {
        var counts = [Int](repeating: 0, count: 16)
        for length in lengths where length > 0 && length < 16 {
            counts[length] += 1
        }
        var offsets = [Int](repeating: 0, count: 16)
        for length in 1..<15 {
            offsets[length + 1] = offsets[length] + counts[length]
        }
        var symbols = [Int](repeating: 0, count: lengths.filter({ $0 > 0 }).count)
        for (symbol, length) in lengths.enumerated() where length > 0 && length < 16 {
            symbols[offsets[length]] = symbol
            offsets[length] += 1
        }
        self.counts = counts
        self.symbols = symbols
    }

    func decode(_ reader: inout LogbookBitReader) throws -> Int {
        var code = 0
        var first = 0
        var index = 0
        for length in 1...15 {
            code |= try reader.bits(1)
            let count = counts[length]
            let offset = code - first
            if offset >= 0 && offset < count && index + offset < symbols.count {
                return symbols[index + offset]
            }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        throw LogbookWorkbookError.invalidTemplate("deflate 허프만 코드가 올바르지 않습니다.")
    }
}

private enum LogbookInflate {

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                     35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                       257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                       8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    static func decompress(_ bytes: [UInt8], expectedSize: Int) throws -> [UInt8] {
        var reader = LogbookBitReader(bytes: bytes)
        var output: [UInt8] = []
        output.reserveCapacity(expectedSize)

        var isFinal = false
        while !isFinal {
            isFinal = try reader.bits(1) == 1
            let blockType = try reader.bits(2)
            switch blockType {
            case 0:
                reader.alignToByte()
                let length = Int(try reader.byte()) | (Int(try reader.byte()) << 8)
                let inverse = Int(try reader.byte()) | (Int(try reader.byte()) << 8)
                guard length == (~inverse & 0xFFFF) else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 저장 블록 길이가 맞지 않습니다.")
                }
                for _ in 0..<length {
                    output.append(try reader.byte())
                }
            case 1:
                let tables = fixedTables()
                try inflateBlock(reader: &reader, output: &output,
                                 literal: tables.0, distance: tables.1, expectedSize: expectedSize)
            case 2:
                let tables = try dynamicTables(reader: &reader)
                try inflateBlock(reader: &reader, output: &output,
                                 literal: tables.0, distance: tables.1, expectedSize: expectedSize)
            default:
                throw LogbookWorkbookError.invalidTemplate("deflate 블록 형식이 올바르지 않습니다.")
            }
            guard output.count <= expectedSize else {
                throw LogbookWorkbookError.invalidTemplate("deflate 해제 결과가 예상보다 큽니다.")
            }
        }
        return output
    }

    private static func inflateBlock(reader: inout LogbookBitReader, output: inout [UInt8],
                                     literal: LogbookHuffman, distance: LogbookHuffman,
                                     expectedSize: Int) throws {
        while true {
            let symbol = try literal.decode(&reader)
            if symbol < 256 {
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                let lengthIndex = symbol - 257
                guard lengthIndex >= 0 && lengthIndex < lengthBase.count else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 길이 코드가 올바르지 않습니다.")
                }
                var length = lengthBase[lengthIndex]
                if lengthExtra[lengthIndex] > 0 {
                    length += try reader.bits(lengthExtra[lengthIndex])
                }
                let distanceSymbol = try distance.decode(&reader)
                guard distanceSymbol >= 0 && distanceSymbol < distanceBase.count else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 거리 코드가 올바르지 않습니다.")
                }
                var distanceValue = distanceBase[distanceSymbol]
                if distanceExtra[distanceSymbol] > 0 {
                    distanceValue += try reader.bits(distanceExtra[distanceSymbol])
                }
                guard distanceValue <= output.count else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 거리가 출력보다 큽니다.")
                }
                var start = output.count - distanceValue
                for _ in 0..<length {
                    output.append(output[start])
                    start += 1
                }
            }
            guard output.count <= expectedSize else {
                throw LogbookWorkbookError.invalidTemplate("deflate 해제 결과가 예상보다 큽니다.")
            }
        }
    }

    private static func fixedTables() -> (LogbookHuffman, LogbookHuffman) {
        var literalLengths = [Int](repeating: 0, count: 288)
        for symbol in 0..<288 {
            switch symbol {
            case 0...143:
                literalLengths[symbol] = 8
            case 144...255:
                literalLengths[symbol] = 9
            case 256...279:
                literalLengths[symbol] = 7
            default:
                literalLengths[symbol] = 8
            }
        }
        let distanceLengths = [Int](repeating: 5, count: 30)
        return (LogbookHuffman(lengths: literalLengths), LogbookHuffman(lengths: distanceLengths))
    }

    private static func dynamicTables(reader: inout LogbookBitReader) throws -> (LogbookHuffman, LogbookHuffman) {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeLengthCount = try reader.bits(4) + 4
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

        var codeLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount {
            codeLengths[order[index]] = try reader.bits(3)
        }
        let codeHuffman = LogbookHuffman(lengths: codeLengths)

        var lengths = [Int](repeating: 0, count: literalCount + distanceCount)
        var index = 0
        while index < lengths.count {
            let symbol = try codeHuffman.decode(&reader)
            switch symbol {
            case 0...15:
                lengths[index] = symbol
                index += 1
            case 16:
                guard index > 0 else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 코드 길이 반복이 올바르지 않습니다.")
                }
                let previous = lengths[index - 1]
                let repeatCount = 3 + (try reader.bits(2))
                guard index + repeatCount <= lengths.count else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 코드 길이가 넘칩니다.")
                }
                for _ in 0..<repeatCount {
                    lengths[index] = previous
                    index += 1
                }
            case 17:
                let repeatCount = 3 + (try reader.bits(3))
                guard index + repeatCount <= lengths.count else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 코드 길이가 넘칩니다.")
                }
                index += repeatCount
            case 18:
                let repeatCount = 11 + (try reader.bits(7))
                guard index + repeatCount <= lengths.count else {
                    throw LogbookWorkbookError.invalidTemplate("deflate 코드 길이가 넘칩니다.")
                }
                index += repeatCount
            default:
                throw LogbookWorkbookError.invalidTemplate("deflate 코드 길이 기호가 올바르지 않습니다.")
            }
        }
        guard lengths[256] != 0 else {
            throw LogbookWorkbookError.invalidTemplate("deflate 끝 기호가 없습니다.")
        }
        let literal = LogbookHuffman(lengths: Array(lengths[0..<literalCount]))
        let distance = LogbookHuffman(lengths: Array(lengths[literalCount..<lengths.count]))
        return (literal, distance)
    }
}
