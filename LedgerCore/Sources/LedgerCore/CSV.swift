import Foundation

/// 最小化的 RFC 4180 解析器：支持引号字段、字段内逗号/换行、"" 转义、CRLF 和 UTF-8 BOM。
public enum CSV {
    public static func parse(_ text: String) -> [[String]] {
        var characters = Array(text)
        if characters.first == "\u{FEFF}" { characters.removeFirst() }

        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = 0

        func endRow() {
            row.append(field)
            field = ""
            // 跳过完全空白的行
            if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
            row = []
        }

        while index < characters.count {
            let character = characters[index]
            if inQuotes {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else {
                switch character {
                case "\"":
                    inQuotes = true
                case ",":
                    row.append(field)
                    field = ""
                case "\n", "\r\n", "\r":
                    endRow()
                default:
                    field.append(character)
                }
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}
