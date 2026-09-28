@testable import DiffViewKit
import Testing

/// `UnifiedDiff.parse` over `git diff` output shapes: what the Changes
/// window's workspace view shows (ADR 0017, amended 2026-09-28).
struct UnifiedDiffParseTests {
    private let modified = """
        diff --git a/README.md b/README.md
        index 1111111..2222222 100644
        --- a/README.md
        +++ b/README.md
        @@ -3,4 +3,4 @@ Intro
         keep one
        -the old line
        +train old line
         keep two
        @@ -20,2 +20,3 @@
         tail
        +added at end
         last
        \\ No newline at end of file

        """

    @Test("a modified file's hunks carry the real line numbers from their @@ headers")
    func modifiedFile() throws {
        let files = UnifiedDiff.parse(modified)
        let file = try #require(files.first)
        #expect(files.count == 1)
        #expect(file.path == "README.md")
        #expect(file.status == .modified)
        #expect(file.hunks.count == 2)
        #expect(file.hunks[0].title == "@@ -3,4 +3,4 @@ Intro")
        let first = file.hunks[0].lines
        #expect(first.map(\.kind) == [.context, .removed, .added, .context])
        #expect(first[0].oldNumber == 3 && first[0].newNumber == 3)
        #expect(first[1].oldNumber == 4 && first[1].newNumber == nil)
        #expect(first[2].oldNumber == nil && first[2].newNumber == 4)
        #expect(first[3].oldNumber == 5 && first[3].newNumber == 5)
        let second = file.hunks[1].lines
        #expect(second.map(\.text) == ["tail", "added at end", "last"])
        #expect(second[2].oldNumber == 21 && second[2].newNumber == 22)
        #expect(file.lines.addedCount == 2 && file.lines.removedCount == 1)
    }

    @Test("new, deleted, renamed and binary files are told apart, one FileDiff each")
    func statuses() {
        let text = """
            diff --git a/new.txt b/new.txt
            new file mode 100644
            index 0000000..1111111
            --- /dev/null
            +++ b/new.txt
            @@ -0,0 +1,2 @@
            +one
            +two
            diff --git a/gone.txt b/gone.txt
            deleted file mode 100644
            index 1111111..0000000
            --- a/gone.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -bye
            diff --git a/old name.txt b/new name.txt
            similarity index 100%
            rename from old name.txt
            rename to new name.txt
            diff --git a/logo.png b/logo.png
            index 1111111..2222222 100644
            Binary files a/logo.png and b/logo.png differ

            """
        let files = UnifiedDiff.parse(text)
        #expect(files.map(\.path) == ["new.txt", "gone.txt", "new name.txt", "logo.png"])
        #expect(files.map(\.status) == [
            .added, .deleted, .renamed(from: "old name.txt"), .binary,
        ])
        #expect(files[0].lines.map(\.newNumber) == [1, 2])
        #expect(files[1].lines.map(\.oldNumber) == [1])
        #expect(files[2].hunks.isEmpty)
    }

    @Test("a quoted path is unquoted, octal bytes included")
    func quotedPath() {
        let text = """
            diff --git "a/caf\\303\\251.md" "b/caf\\303\\251.md"
            --- "a/caf\\303\\251.md"
            +++ "b/caf\\303\\251.md"
            @@ -1 +1 @@
            -a
            +b

            """
        #expect(UnifiedDiff.parse(text).map(\.path) == ["café.md"])
    }

    @Test("empty output is no files")
    func empty() {
        #expect(UnifiedDiff.parse("").isEmpty)
    }

    @Test("a count-less hunk range starts at its one number")
    func countLessRange() {
        #expect(UnifiedDiff.hunkHeader("@@ -7 +9 @@")! == (7, 9))
    }
}
