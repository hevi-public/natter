import NatterProtocol
import Testing
@testable import NatterApp

// The empty-chat placeholder's wording and visibility (natter#247). The view is
// not tested here: its sentences and its show/hide rule are, because a person
// reads the sentences and a rule is easy to change without noticing.

struct EmptyTranscriptHowToTalkTests {
    /// Press Start appears only where the session is not running, and open mic
    /// never says it twice.
    @Test(
        "each mic mode gives its own sentence, with and without a running session",
        arguments: [
            (MicMode.open, false, "Natter listens once you press Start"),
            (MicMode.open, true, "Natter is listening, so just start talking"),
            (MicMode.pushToTalk, false, "Press Start, then hold Space to talk"),
            (MicMode.pushToTalk, true, "Hold Space to talk"),
            (MicMode.toggle, false, "Press Start, then press Space or the stem to talk"),
            (MicMode.toggle, true, "Press Space or the stem to talk"),
        ])
    func sentencePerModeAndState(micMode: MicMode, isRunning: Bool, expected: String) {
        #expect(EmptyTranscriptView.howToTalk(micMode: micMode, isRunning: isRunning) == expected)
    }
}

struct EmptyTranscriptSummaryTests {
    @Test("the summary names the model, the folder and the mic mode, in that order")
    func allPartsInOrder() {
        #expect(EmptyTranscriptView.summary(model: "Sonnet", folder: "natter", micMode: .toggle)
            == "Sonnet · natter · Toggle")
    }

    @Test("a missing model or folder is left out with no stray separator")
    func missingPartsLeftOut() {
        #expect(EmptyTranscriptView.summary(model: nil, folder: "natter", micMode: .open)
            == "natter · Open mic")
        #expect(EmptyTranscriptView.summary(model: "Sonnet", folder: nil, micMode: .pushToTalk)
            == "Sonnet · Push to talk")
        #expect(EmptyTranscriptView.summary(model: nil, folder: nil, micMode: .open)
            == "Open mic")
    }

    @Test("an empty model or folder name counts as missing")
    func emptyPartsLeftOut() {
        #expect(EmptyTranscriptView.summary(model: "", folder: "natter", micMode: .open)
            == "natter · Open mic")
        #expect(EmptyTranscriptView.summary(model: "Sonnet", folder: "", micMode: .open)
            == "Sonnet · Open mic")
        #expect(EmptyTranscriptView.summary(model: "", folder: "", micMode: .open)
            == "Open mic")
    }
}

struct EmptyTranscriptFolderNameTests {
    @Test("the folder is named by its last path component, with or without a trailing slash")
    func lastPathComponent() {
        #expect(EmptyTranscriptView.folderName(workspaceDirectory: "/Users/hevi/Projects/natter")
            == "natter")
        #expect(EmptyTranscriptView.folderName(workspaceDirectory: "/Users/hevi/Projects/natter/")
            == "natter")
    }

    @Test("no folder, or an empty path, names nothing rather than the current directory")
    func noFolderIsNil() {
        #expect(EmptyTranscriptView.folderName(workspaceDirectory: nil) == nil)
        #expect(EmptyTranscriptView.folderName(workspaceDirectory: "") == nil)
    }
}

/// The show/hide rule (natter#247, after review): the placeholder shows only
/// while the transcript is empty and nothing is being said, so it never sits
/// over live speech.
struct EmptyTranscriptIsShownTests {
    @Test("the placeholder shows when the transcript is empty and nothing is being said")
    func shownWhenEmptyAndSilent() {
        #expect(EmptyTranscriptView.isShown(transcriptIsEmpty: true, partialText: ""))
    }

    @Test("partial text hides the placeholder, even in an empty chat")
    func hiddenWithPartialText() {
        #expect(!EmptyTranscriptView.isShown(transcriptIsEmpty: true, partialText: "hello"))
    }

    @Test("a transcript with turns hides the placeholder, with or without partial text")
    func hiddenWithTurns() {
        #expect(!EmptyTranscriptView.isShown(transcriptIsEmpty: false, partialText: ""))
        #expect(!EmptyTranscriptView.isShown(transcriptIsEmpty: false, partialText: "hello"))
    }
}
