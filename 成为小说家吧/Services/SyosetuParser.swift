import Foundation

/// Small, dependency-free HTML extraction tuned for the public 小説家になろう pages.
/// The site's templates change occasionally, so every extractor has a conservative fallback.
enum SyosetuParser {
    private static let options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]

    // MARK: Table of contents

    struct TOCResult: Sendable {
        var chapters: [TOCChapter]
        var lastPage: Int
    }

    static func parseTOC(_ html: String) -> TOCResult {
        let titles = matches(#"<div class="p-eplist__chapter-title">([\s\S]*?)</div>"#, in: html)
            .map { (range: $0.range, text: cleanText($0.groups[0])) }
            .sorted { $0.range.location < $1.range.location }

        let itemPattern = #"<div class="p-eplist__sublist">([\s\S]*?)</div>\s*</div>"#
        let items = matches(itemPattern, in: html)
        var chapters: [TOCChapter] = []
        var seen = Set<Int>()

        for item in items {
            let block = item.groups[0]
            guard let href = firstGroup(#"href="/[^/"]+/(\d+)/""#, in: block),
                  let index = Int(href) else { continue }
            guard !seen.contains(index) else { continue }
            seen.insert(index)

            let chapterTitle = firstGroup(#"class="p-eplist__subtitle">([\s\S]*?)</a>"#, in: block)
                .map(cleanText) ?? "第\(index)话"
            let dateText = firstGroup(#"<div class="p-eplist__update">\s*(\d{4}/\d{2}/\d{2} \d{2}:\d{2})"#, in: block)
            let groupTitle = titles.last(where: { $0.range.location < item.range.location })?.text

            chapters.append(TOCChapter(
                index: index,
                title: chapterTitle.isEmpty ? "第\(index)话" : chapterTitle,
                updatedAt: dateText.flatMap(parseSiteDate),
                group: groupTitle
            ))
        }

        if chapters.isEmpty {
            // Older or unusual layouts: accept any episode link inside the episode list.
            let fallback = matches(#"href="/[^/"]+/(\d+)/"[^>]*class="p-eplist__subtitle"[^>]*>([\s\S]*?)</a>"#, in: html)
            for match in fallback {
                guard let index = Int(match.groups[0]), !seen.contains(index) else { continue }
                seen.insert(index)
                chapters.append(TOCChapter(
                    index: index,
                    title: cleanText(match.groups[1]),
                    updatedAt: nil,
                    group: nil
                ))
            }
        }

        chapters.sort { $0.index < $1.index }
        let lastPage = matches(#"\?p=(\d+)"#, in: html)
            .compactMap { Int($0.groups[0]) }
            .max() ?? 1
        return TOCResult(chapters: chapters, lastPage: lastPage)
    }

    // MARK: Chapter

    static func parseChapter(_ html: String,
                             novelCode: String,
                             index: Int,
                             fallbackTitle: String) -> Chapter? {
        let pageTitle = firstGroup(#"<h1 class="p-novel__title[^"]*">([\s\S]*?)</h1>"#, in: html)
            .map(cleanText) ?? fallbackTitle

        let prefaceHTML = firstGroup(
            #"<div class="js-novel-text p-novel__text p-novel__text--preface">([\s\S]*?)</div>"#,
            in: html
        )
        let bodyHTML = firstGroup(
            #"<div class="js-novel-text p-novel__text">([\s\S]*?)</div>"#,
            in: html
        )
        let afterwordHTML = firstGroup(
            #"<div class="js-novel-text p-novel__text p-novel__text--afterword">([\s\S]*?)</div>"#,
            in: html
        )

        let body = paragraphs(from: bodyHTML ?? "")
        guard !body.isEmpty else { return nil }

        return Chapter(
            novelCode: novelCode.uppercased(),
            index: index,
            title: pageTitle.isEmpty ? fallbackTitle : pageTitle,
            group: nil,
            preface: paragraphs(from: prefaceHTML ?? ""),
            paragraphs: body,
            afterword: paragraphs(from: afterwordHTML ?? ""),
            fetchedAt: .now
        )
    }

    static func paragraphs(from fragment: String) -> [String] {
        guard !fragment.isEmpty else { return [] }
        var result: [String] = []
        let paragraphMatches = matches(#"<p[^>]*>([\s\S]*?)</p>"#, in: fragment)
        if paragraphMatches.isEmpty {
            let text = cleanText(fragment)
            if !text.isEmpty { result = text.components(separatedBy: "\n") }
        } else {
            for match in paragraphMatches {
                let raw = match.groups[0]
                    .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
                let text = cleanText(raw)
                // Japanese web novels use a full-width space as the first-line
                // indent. cleanText trims it for titles, so restore it here.
                if raw.contains(">　") || raw.hasPrefix("　") {
                    result.append("　" + text.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    result.append(text)
                }
            }
        }
        return result
            .map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func cleanText(_ raw: String) -> String {
        var text = raw
        // Ruby readings are not part of the reading flow; keep the base text only.
        text = text.replacingOccurrences(of: #"<rp[^>]*>[\s\S]*?</rp>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<rt[^>]*>[\s\S]*?</rt>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"</p>\s*<p[^>]*>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        text = decodeEntities(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ text: String) -> String {
        var output = text
        let named: [String: String] = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&#39;": "'", "&apos;": "'", "&nbsp;": " ",
            "&hellip;": "…", "&mdash;": "—", "&ndash;": "–",
        ]
        for (entity, replacement) in named {
            output = output.replacingOccurrences(of: entity, with: replacement)
        }
        let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#)
        let ns = output as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = regex?.matches(in: output, range: range) ?? []
        for match in matches.reversed() {
            guard match.numberOfRanges > 1 else { continue }
            let value = ns.substring(with: match.range(at: 1))
            let scalarValue: UInt32?
            if value.lowercased().hasPrefix("x") {
                scalarValue = UInt32(value.dropFirst(), radix: 16)
            } else {
                scalarValue = UInt32(value)
            }
            if let scalarValue, let scalar = UnicodeScalar(scalarValue),
               let swiftRange = Range(match.range, in: output) {
                output.replaceSubrange(swiftRange, with: String(Character(scalar)))
            }
        }
        return output
    }

    // MARK: Regex helpers

    struct Match {
        var range: NSRange
        var groups: [String]
    }

    static func matches(_ pattern: String, in text: String) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.matches(in: text, range: range).map { result in
            var groups: [String] = []
            if result.numberOfRanges > 1 {
                for index in 1..<result.numberOfRanges {
                    if result.range(at: index).location != NSNotFound {
                        groups.append(ns.substring(with: result.range(at: index)))
                    } else {
                        groups.append("")
                    }
                }
            }
            return Match(range: result.range, groups: groups)
        }
    }

    static func firstGroup(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text).first?.groups.first
    }

    static func parseSiteDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter.date(from: text)
    }
}
