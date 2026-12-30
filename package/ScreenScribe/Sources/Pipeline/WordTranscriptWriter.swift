import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ScreenScribeCore

public enum WordTranscriptStyle: Sendable {
    case jeffersonMondada
    case jordanHenderson
}

public enum WordExportError: LocalizedError {
    case writeFailed(String)
    case imageFailed(String)
    case archiveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .writeFailed(let detail): "Word export failed: \(detail)"
        case .imageFailed(let detail): "A screenshot could not be added to the Word document: \(detail)"
        case .archiveFailed(let detail): "The Word package could not be written: \(detail)"
        }
    }
}

/// Writes a real .docx package containing the timed transcript, titled with
/// the recording name. Uses the system ditto archiver and no images.
public struct WordTranscriptWriter: Sendable {
    public init() {}

    public func write(
        document: TranscriptDocument,
        style: WordTranscriptStyle,
        screenshots: [ExportedScreenshot] = [],
        resourceDirectory: URL? = nil,
        to destination: URL
    ) throws {
        _ = resourceDirectory
        let images = makeImages(screenshots)
        let body: String
        switch style {
        case .jeffersonMondada:
            body = jeffersonBody(document: document, images: images)
        case .jordanHenderson:
            body = jordanBody(document: document, images: images)
        }
        try writePackage(body: body, images: images, document: document, to: destination)
    }

    private struct WordImage {
        var number: Int
        var filename: String
        var data: Data
        var widthEMU: Int
        var heightEMU: Int
        var figureNumber: Int
        var eventID: UUID
    }

    private func thumbnailData(_ url: URL, maxPixel: Int) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary
              )
        else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private struct WordCell {
        var text: String
        var images: [WordImage] = []
        var style: String = "Normal"
    }

    private func makeImages(_ screenshots: [ExportedScreenshot]) -> [WordImage] {
        screenshots.enumerated().compactMap { index, screenshot in
            guard let data = thumbnailData(screenshot.url, maxPixel: 420) else { return nil }
            let maxWidth = 125.0
            let ratio = Double(screenshot.pixelHeight) / Double(max(1, screenshot.pixelWidth))
            let width = Int(maxWidth)
            let height = max(60, Int(maxWidth * ratio))
            return WordImage(
                number: index + 1,
                filename: "screenshot\(index + 1).jpg",
                data: data,
                widthEMU: width * 9525,
                heightEMU: height * 9525,
                figureNumber: screenshot.figureNumber,
                eventID: screenshot.eventID
            )
        }
    }

    // MARK: - Jordan/Henderson body

    private func jordanBody(document: TranscriptDocument, images: [WordImage]) -> String {
        let turns = ActivityTurnBuilder.build(from: document)
        let byEvent = Dictionary(grouping: images, by: \.eventID)
        var output = heading(document.source.filename, level: 1)
        output += table(
            headers: ["Time", "Activity", "Talk", "Visible activity"],
            rows: turns.map { turn in
                [
                    WordCell(text: turn.timeRange),
                    WordCell(text: turn.title),
                    WordCell(text: turn.speech.isEmpty ? "—" : turn.speech),
                    WordCell(
                        text: turn.summary.isEmpty ? "—" : turn.summary,
                        images: turn.screenEventIDs.flatMap { byEvent[$0] ?? [] }
                    )
                ]
            },
            widths: [1200, 1800, 3800, 2800]
        )
        return output
    }

    // MARK: - Jefferson/Mondada body

    private func jeffersonBody(document: TranscriptDocument, images: [WordImage]) -> String {
        let byFigure = Dictionary(uniqueKeysWithValues: images.map { ($0.figureNumber, $0) })
        var output = heading(document.source.filename, level: 1)
        let rendered = JeffersonMondadaExporter().render(document: document)
        let blocks = jeffersonBlocks(from: rendered)
        output += table(
            rows: blocks.map { block in
                let figures = figureNumbers(in: block).compactMap { byFigure[$0] }
                return [
                    WordCell(text: "", images: figures),
                    WordCell(text: block, style: "Mono")
                ]
            },
            widths: [1_900, 7_700]
        )
        return output
    }

    private func jeffersonBlocks(from rendered: String) -> [String] {
        var blocks: [String] = []
        var current: [String] = []
        for line in rendered.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            if Self.isJeffersonHeader(text) {
                if !current.isEmpty {
                    blocks.append(current.joined(separator: "\n"))
                    current.removeAll(keepingCapacity: true)
                }
                current.append(text)
            } else if !current.isEmpty {
                current.append(text)
            } else if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                current.append(text)
            }
        }
        if !current.isEmpty {
            blocks.append(current.joined(separator: "\n"))
        }
        return blocks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func isJeffersonHeader(_ line: String) -> Bool {
        let trimmed = line.drop(while: { $0 == " " })
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return false }
        return parts[0].contains(":") && parts[0].contains(".") && Int(parts[1]) != nil
    }

    private static let figureExpression = try? NSRegularExpression(pattern: #"#fig\.(\d+)"#)

    private func figureNumbers(in block: String) -> [Int] {
        guard let expression = Self.figureExpression else { return [] }
        let ns = block as NSString
        return Array(Set(
            expression.matches(in: block, range: NSRange(location: 0, length: ns.length)).compactMap {
                Int(ns.substring(with: $0.range(at: 1)))
            }
        )).sorted()
    }

    // MARK: - Common body pieces

    // MARK: - Package

    private func writePackage(
        body: String,
        images: [WordImage],
        document: TranscriptDocument,
        to destination: URL
    ) throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("ScreenScribeWord-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        do {
            try fileManager.createDirectory(at: root.appendingPathComponent("word/_rels", isDirectory: true), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: root.appendingPathComponent("word/media", isDirectory: true), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: root.appendingPathComponent("_rels", isDirectory: true), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: root.appendingPathComponent("docProps", isDirectory: true), withIntermediateDirectories: true)
        } catch {
            throw WordExportError.writeFailed(error.localizedDescription)
        }

        let documentXML = documentXML(body: body)
        let stylesXML = stylesXML()
        let contentTypes = contentTypesXML()
        let rootRels = rootRelationshipsXML()
        let documentRels = documentRelationshipsXML(images: images)
        let core = corePropertiesXML(document: document)

        do {
            try contentTypes.write(to: root.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)
            try rootRels.write(to: root.appendingPathComponent("_rels/.rels"), atomically: true, encoding: .utf8)
            try documentXML.write(to: root.appendingPathComponent("word/document.xml"), atomically: true, encoding: .utf8)
            try stylesXML.write(to: root.appendingPathComponent("word/styles.xml"), atomically: true, encoding: .utf8)
            try documentRels.write(to: root.appendingPathComponent("word/_rels/document.xml.rels"), atomically: true, encoding: .utf8)
            try core.write(to: root.appendingPathComponent("docProps/core.xml"), atomically: true, encoding: .utf8)
            for image in images {
                try image.data.write(to: root.appendingPathComponent("word/media/\(image.filename)"))
            }
        } catch {
            throw WordExportError.writeFailed(error.localizedDescription)
        }

        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw WordExportError.writeFailed(error.localizedDescription)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", root.path, destination.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw WordExportError.archiveFailed(error.localizedDescription)
        }
        guard process.terminationStatus == 0 else {
            throw WordExportError.archiveFailed("ditto exited with status \(process.terminationStatus)")
        }
    }

    private func documentXML(body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
        <w:body>
        \(body)
        <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr>
        </w:body>
        </w:document>
        """
    }

    private func stylesXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Helvetica" w:hAnsi="Helvetica" w:cs="Helvetica"/><w:sz w:val="20"/><w:sz-cs w:val="20"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="90" w:line="264" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>
        <w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:rPr><w:b/><w:sz w:val="40"/><w:color w:val="1F4E79"/></w:rPr><w:pPr><w:spacing w:after="180"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:rPr><w:b/><w:sz w:val="30"/><w:color w:val="1F4E79"/></w:rPr><w:pPr><w:keepNext/><w:spacing w:before="240" w:after="120"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:rPr><w:b/><w:sz w:val="24"/><w:color w:val="2F5597"/></w:rPr><w:pPr><w:keepNext/><w:spacing w:before="200" w:after="100"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:rPr><w:i/><w:color w:val="595959"/></w:rPr><w:pPr><w:spacing w:after="160"/><w:ind w:left="360"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="Caption"><w:name w:val="Caption"/><w:basedOn w:val="Normal"/><w:rPr><w:sz w:val="16"/><w:color w:val="595959"/></w:rPr><w:pPr><w:spacing w:after="120"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="Mono"><w:name w:val="Mono"/><w:basedOn w:val="Normal"/><w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo" w:cs="Menlo"/><w:sz w:val="14"/><w:sz-cs w:val="14"/></w:rPr><w:pPr><w:spacing w:after="20" w:line="220" w:lineRule="auto"/></w:pPr></w:style>
        <w:style w:type="paragraph" w:styleId="CaptionMono"><w:name w:val="Caption Mono"/><w:basedOn w:val="Mono"/><w:rPr><w:sz w:val="12"/><w:color w:val="595959"/></w:rPr></w:style>
        <w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/><w:tblPr><w:tblBorders><w:top w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:left w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:bottom w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:right w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:insideH w:val="single" w:sz="4" w:space="0" w:color="D9D9D9"/><w:insideV w:val="single" w:sz="4" w:space="0" w:color="D9D9D9"/></w:tblBorders></w:tblPr></w:style>
        </w:styles>
        """
    }

    private func contentTypesXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Default Extension="jpg" ContentType="image/jpeg"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
        </Types>
        """
    }

    private func rootRelationshipsXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
        </Relationships>
        """
    }

    private func documentRelationshipsXML(images: [WordImage]) -> String {
        var relationships = [
            "<Relationship Id=\"rIdStyles\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        ]
        for image in images {
            relationships.append(
                "<Relationship Id=\"rIdShot\(image.number)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/\(image.filename)\"/>"
            )
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        \(relationships.joined(separator: "\n"))
        </Relationships>
        """
    }

    private func corePropertiesXML(document: TranscriptDocument) -> String {
        let date = document.createdAt.ISO8601Format()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        <dc:title>\(xml(document.source.filename))</dc:title>
        <dc:creator>ScreenScribe</dc:creator>
        <dcterms:created xsi:type="dcterms:W3CDTF">\(date)</dcterms:created>
        </cp:coreProperties>
        """
    }

    // MARK: - XML helpers

    private func heading(_ text: String, level: Int) -> String {
        paragraph(text, style: level == 1 ? "Title" : "Heading\(level)")
    }

    private func paragraph(
        _ text: String,
        style: String = "Normal",
        bold: Bool = false,
        color: String? = nil
    ) -> String {
        let runs = text
            .components(separatedBy: "\n")
            .enumerated()
            .map { index, line in
                var properties = ""
                if bold { properties += "<w:b/>" }
                if let color { properties += "<w:color w:val=\"\(color)\"/>" }
                let runProperties = properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>"
                let prefix = index == 0 ? "" : "<w:br/>"
                return "<w:r>\(runProperties)\(prefix)<w:t xml:space=\"preserve\">\(xml(line))</w:t></w:r>"
            }
            .joined()
        return "<w:p><w:pPr><w:pStyle w:val=\"\(style)\"/></w:pPr>\(runs)</w:p>"
    }

    private func imageParagraph(_ image: WordImage) -> String {
        """
        <w:p><w:pPr><w:jc w:val="center"/><w:spacing w:after="80"/></w:pPr><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(image.widthEMU)" cy="\(image.heightEMU)"/><wp:docPr id="\(image.number)" name="Screenshot \(image.number)"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(image.number)" name="screenshot\(image.number).jpg"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdShot\(image.number)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(image.widthEMU)" cy="\(image.heightEMU)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        """
    }

    private func table(headers: [String], rows: [[WordCell]], widths: [Int]) -> String {
        let grid = widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        let header = tableRow(cells: headers.map { WordCell(text: $0) }, widths: widths, header: true)
        let body = rows.map { tableRow(cells: $0, widths: widths, header: false) }.joined()
        return """
        <w:tbl>
        <w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="0" w:type="auto"/><w:tblBorders>
        <w:top w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:left w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:bottom w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:right w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:insideH w:val="single" w:sz="4" w:space="0" w:color="D9D9D9"/>
        <w:insideV w:val="single" w:sz="4" w:space="0" w:color="D9D9D9"/>
        </w:tblBorders><w:tblCellMar><w:top w:w="60" w:type="dxa"/><w:left w:w="90" w:type="dxa"/><w:bottom w:w="60" w:type="dxa"/><w:right w:w="90" w:type="dxa"/></w:tblCellMar></w:tblPr>
        <w:tblGrid>\(grid)</w:tblGrid>
        \(header)\(body)
        </w:tbl>
        """
    }

    private func table(rows: [[WordCell]], widths: [Int]) -> String {
        let grid = widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        let body = rows.map { tableRow(cells: $0, widths: widths, header: false) }.joined()
        return """
        <w:tbl>
        <w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="0" w:type="auto"/><w:tblBorders>
        <w:top w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:left w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:bottom w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:right w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>
        <w:insideH w:val="single" w:sz="4" w:space="0" w:color="D9D9D9"/>
        <w:insideV w:val="single" w:sz="4" w:space="0" w:color="D9D9D9"/>
        </w:tblBorders><w:tblCellMar><w:top w:w="60" w:type="dxa"/><w:left w:w="90" w:type="dxa"/><w:bottom w:w="60" w:type="dxa"/><w:right w:w="90" w:type="dxa"/></w:tblCellMar></w:tblPr>
        <w:tblGrid>\(grid)</w:tblGrid>
        \(body)
        </w:tbl>
        """
    }

    private func tableRow(cells: [WordCell], widths: [Int], header: Bool) -> String {
        let values = cells.enumerated().map { index, cell in
            let width = index < widths.count ? widths[index] : 1500
            let shading = header ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"D9E2F3\"/>" : ""
            let bold = header ? "<w:b/>" : ""
            var content = cell.text
                .components(separatedBy: "\n")
                .map { line in
                    "<w:p><w:pPr><w:pStyle w:val=\"\(cell.style)\"/><w:spacing w:after=\"0\"/></w:pPr><w:r><w:rPr>\(bold)</w:rPr><w:t xml:space=\"preserve\">\(xml(line))</w:t></w:r></w:p>"
                }
                .joined()
            for image in cell.images {
                content += imageParagraph(image)
            }
            return "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(shading)</w:tcPr>\(content)</w:tc>"
        }
        return "<w:tr>\(values.joined())</w:tr>"
    }

    private func xml(_ value: String) -> String {
        TranscriptText.xmlCompatible(value)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
