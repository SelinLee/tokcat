import Foundation
import RegexBuilder

/// Dictionary Services supplies plain text. Only split at explicit dictionary
/// markers, and keep the original for the launcher's Copy Definition action.
public struct LauncherDictionaryEntry: Sendable {
    public enum Paragraph: Equatable, Sendable {
        case pronunciation(word: String, phonetics: String)
        case partOfSpeech(String)
        case sense(marker: String, text: String)
        case example(String)
        case text(String)
    }

    public let original: String
    public let paragraphs: [Paragraph]

    public init(_ definition: String) {
        original = definition
        var rows: [Paragraph] = []
        var body = definition[...]

        // A bare pipe can also separate Chinese examples. Require a labelled
        // pronunciation or a Chinese headword and pinyin before a sense.
        if let header = body.prefixMatch(of: #/([^\s|]+(?:\h+\d+)?)\h+\|\h*((?:BrE|AmE)\h+[^|\r\n]+?)\h*\|\h*/#) {
            rows.append(.pronunciation(word: String(header.1), phonetics: String(header.2)))
            body = body[header.range.upperBound...]
        } else if let header = body.prefixMatch(of: #/(\p{Han}+)\h+([\p{Latin}\p{M}'’·•]+)\h+(?=①)/#) {
            rows.append(.pronunciation(word: String(header.1), phonetics: String(header.2)))
            body = body[header.range.upperBound...]
        }

        // Single-part entries often omit “A.” after the phonetics.
        let part = Regex {
            ChoiceOf {
                #/(?:transitive|intransitive|reflexive|auxiliary|modal)\h+verb|plural\h+noun/#
                #/noun|verb|adjective|adverb|pronoun|preposition|conjunction|exclamation/#
                #/interjection|determiner|article|abbreviation|prefix|suffix/#
            }
            Anchor.wordBoundary
        }
        if !rows.isEmpty, let tag = body.prefixMatch(of: part) {
            rows.append(.partOfSpeech(String(tag.0)))
            body = body[tag.range.upperBound...]
        }

        // A letter followed by a period alone may be a person's initial.
        let markers = body.matches(of: ChoiceOf {
            #/[①-⑳㉑-㉟㊱-㊿](?:[动名形副代数介连量助叹拟](?=\h))?|▸/#
            Regex {
                Anchor.wordBoundary
                #/[A-Z]\.\h+(?:\[[^\]\r\n]+\]\h+|(?:[a-z'-]+\h+){0,4}?)/#
                part
            }
        })
        if rows.isEmpty && markers.isEmpty {
            paragraphs = [.text(definition)]
            return
        }

        let lead = body[..<(markers.first?.range.lowerBound ?? body.endIndex)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !lead.isEmpty { rows.append(.text(lead)) }
        for (index, marker) in markers.enumerated() {
            let next = index + 1 < markers.count ? markers[index + 1].range.lowerBound : body.endIndex
            let content = body[marker.range.upperBound..<next].trimmingCharacters(in: .whitespacesAndNewlines)
            let label = String(marker.0)
            if label == "▸" {
                rows.append(.example(content))
            } else if label.first?.isNumber == true {
                rows.append(.sense(marker: label, text: content))
            } else {
                rows.append(.partOfSpeech(label))
                if !content.isEmpty { rows.append(.text(content)) }
            }
        }
        paragraphs = rows
    }
}
