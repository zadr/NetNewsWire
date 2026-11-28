//
//  ArticleRenderer+Transcript.swift
//  NetNewsWire
//

import Foundation
import RSCore
import Articles
import Transcription

/// HTML for a podcast episode’s transcript, added after the enclosures.
extension ArticleRenderer {

	/// Element ID of the transcript section. main.js’s `updateTranscript` replaces its contents as transcription progresses.
	static let transcriptElementID = "nnw-transcript"

	/// Empty for articles without audio. Otherwise a section with the transcript, transcription progress or failure,
	/// and — when it can be transcribed — a Transcribe Episode button. When this device can’t transcribe, the section says so.
	static func transcriptSectionHTML(article: Article) -> String {
		guard let audioAttachment = TranscriptionManager.shared.audioAttachment(for: article) else {
			return ""
		}
		let articleID = article.articleID.escapingSpecialXMLCharacters
		let audioURL = audioAttachment.url.escapingSpecialXMLCharacters
		return "<section id=\"\(transcriptElementID)\" class=\"nnw-transcript\" data-article-id=\"\(articleID)\" data-audio-url=\"\(audioURL)\">\(transcriptContentHTML(article: article))</section>"
	}

	/// The contents of the transcript section: transcription progress or failure, if any,
	/// then the transcript, if any — which stays while it’s being transcribed again.
	/// Without a transcript, it’s why this device can’t transcribe, or a button that starts transcribing.
	static func transcriptContentHTML(article: Article) -> String {
		let transcriptionManager = TranscriptionManager.shared
		var html = ""

		switch transcriptionManager.state(for: article) {
		case .inProgress(let progress):
			html += statusHTML(TranscriptionManager.description(of: progress))
		case .failed(let error):
			let format = NSLocalizedString("Transcription failed: %@", comment: "Transcript status in article view")
			html += statusHTML(String(format: format, error.localizedDescription))
		case nil:
			break
		}

		if let transcript = transcriptionManager.transcript(for: article) {
			html += transcriptHTML(transcript)
		} else if !transcriptionManager.isSupported {
			html += statusHTML(Transcriber.unsupportedError.localizedDescription)
		}
		if transcriptionManager.canPerform(.transcribe, on: article) {
			html += transcribeButtonHTML
		}
		return html
	}

	/// JavaScript that brings the transcript section up to date in a page showing `article`, without reloading the page.
	/// With `revealsStatus`, it also scrolls the transcription status into view — it’s at the end of the article, often offscreen.
	static func updateTranscriptJavaScript(article: Article, revealsStatus: Bool = false) -> String? {
		let arguments: [Any] = [article.articleID, transcriptContentHTML(article: article), revealsStatus]
		guard let data = try? JSONSerialization.data(withJSONObject: arguments), let json = String(data: data, encoding: .utf8) else {
			return nil
		}
		return "updateTranscript(...\(json));"
	}
}

private extension ArticleRenderer {

	static func transcriptHTML(_ transcript: Transcript) -> String {
		let title = NSLocalizedString("Transcript", comment: "Transcript heading in article view")
		var html = "<h2 class=\"nnw-transcript-title\">\(title.escapingSpecialXMLCharacters)</h2>\n"
		let speakerNumbers = speakerNumbers(in: transcript)
		var previousSpeakers = [String]()
		for paragraph in TranscriptParagraph.paragraphs(from: transcript.segments) {
			let segment = paragraph.segment
			html += "<p class=\"nnw-transcript-segment\">"
			html += "<span class=\"nnw-transcript-time\" data-time=\"\(segment.startTime)\">\(durationString(Int(segment.startTime)))</span> "
			// Label a paragraph when its speakers differ from the previous paragraph’s.
			let speakers = speakers(of: segment)
			if !speakers.isEmpty && speakers != previousSpeakers {
				html += "<span class=\"nnw-transcript-speaker\">\(speakerLabel(speakers, numbers: speakerNumbers).escapingSpecialXMLCharacters)</span> "
			}
			previousSpeakers = speakers
			html += segment.text.escapingSpecialXMLCharacters
			for interjection in paragraph.interjections {
				html += " <span class=\"nnw-transcript-interjection\">\(interjectionText(interjection, numbers: speakerNumbers).escapingSpecialXMLCharacters)</span>"
			}
			html += "</p>\n"
		}
		return html
	}

	/// Such as “[Speaker 2: Yeah, agreed.]”.
	static func interjectionText(_ segment: TranscriptSegment, numbers: [String: Int]) -> String {
		guard let speaker = segment.speaker else {
			return segment.text
		}
		let format = NSLocalizedString("[%1$@: %2$@]", comment: "Brief interjection by another speaker in a podcast transcript, such as “[Speaker 2: Yeah.]”; the first value is the speaker, the second what they said")
		return String(format: format, speakerLabel([speaker], numbers: numbers), segment.text)
	}

	/// The segment’s speaker, or everyone speaking when there’s crosstalk, main speaker first.
	static func speakers(of segment: TranscriptSegment) -> [String] {
		if let speakers = segment.speakers, !speakers.isEmpty {
			return speakers
		}
		if let speaker = segment.speaker, !speaker.isEmpty {
			return [speaker]
		}
		return []
	}

	/// Speakers are numbered from 1 in order of first appearance in the transcript.
	static func speakerNumbers(in transcript: Transcript) -> [String: Int] {
		var numbers = [String: Int]()
		for segment in transcript.segments {
			for speaker in speakers(of: segment) where numbers[speaker] == nil {
				numbers[speaker] = numbers.count + 1
			}
		}
		return numbers
	}

	/// “Speaker 1”, or “Speaker 1 and Speaker 2” when they talk over each other.
	static func speakerLabel(_ speakers: [String], numbers: [String: Int]) -> String {
		let format = NSLocalizedString("Speaker %ld", comment: "Speaker label in a podcast transcript; the number is the order in which speakers first appear")
		let names = speakers.compactMap { numbers[$0] }.map { String(format: format, $0) }
		return names.formatted(.list(type: .and))
	}

	static func statusHTML(_ status: String) -> String {
		"<p class=\"nnw-transcript-status\">\(status.escapingSpecialXMLCharacters)</p>"
	}

	/// main.js sends the `transcribeEpisode` message when it’s clicked.
	static var transcribeButtonHTML: String {
		"<p><button type=\"button\" class=\"nnw-transcribe-button\">\(TranscriptionManager.Command.transcribe.title.escapingSpecialXMLCharacters)</button></p>"
	}
}
