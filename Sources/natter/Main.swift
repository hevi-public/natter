import Foundation

@main
struct SpeechTest {
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else {
            printUsage()
            exit(64)
        }
        let command = args.removeFirst()
        do {
            switch command {
            case "voices":
                listVoices()
            case "speak":
                try await runSpeak(args)
            case "transcribe":
                try await runTranscribe(args)
            case "listen":
                try await runListen(args)
            case "chat":
                try await runChat(args)
            case "narrate":
                try await runNarrate(args)
            case "trace":
                try await runTrace(args)
            case "canvas-check":
                try await runCanvasCheck(args)
            case "help", "-h", "--help":
                printUsage()
            default:
                fputs("unknown command: \(command)\n\n", stderr)
                printUsage()
                exit(64)
            }
        } catch let code as ExitCode {
            exit(code.code)
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        exit(0)
    }

    static func printUsage() {
        print("""
        natter — the Natter engine's probe harness, and a playground for speech APIs

        This is a tool for testing and trying things, not a supported way to
        chat: the app is that. `natter chat --headless`, driven through piped
        stdin, is how scripts/verify-*.sh check the engine without a microphone.
        As a chat client it lags the app on purpose (no saved conversations, no
        display window, no Markdown), and matching the app is a non-goal.
        Sources/natter/README.md has the details.

        USAGE:
          natter voices [--lang en]
              List available text-to-speech voices.

          natter speak <text> [--engine kokoro|qwen|apple] [--voice <name>] [--out <file>]
              Speak text aloud, or render it to an audio file with --out.
                kokoro = Kokoro-82M on MLX (default); voices: af_heart, bf_emma (British), …
                qwen   = Qwen3-TTS on MLX; voices: vivian, serena, …; --instruct for style
                apple  = AVSpeechSynthesizer; also --rate 0.5, --pitch 1.0

          natter transcribe <audio-file> [--api classic|modern] [--locale en-US]
              Transcribe an audio file.
                classic = SFSpeechRecognizer (SFSpeechURLRecognitionRequest)
                modern  = SpeechAnalyzer/SpeechTranscriber (macOS 26, default)

          natter listen [--api classic|modern] [--locale en-US]
              Live microphone transcription. Press Return to stop.

          natter chat [--engine kokoro|qwen|apple] [--voice <name>] [--locale en-US]
                          [--mic open|ptt|toggle] [--barge-in full|speech|off]
                          [--harness claude|copilot]
              A voice conversation with an agent, run by the same engine as the
              app, for probing it. Speak, pause, and the agent answers aloud; talk
              over it to interrupt. --harness says which agent: claude (Claude
              Code, the default) or copilot (GitHub Copilot CLI). Its replies
              are printed as `claude: …` or `copilot: …`. Return to quit. --headless runs it with no
              microphone or speakers, reading typed lines from stdin (give it
              last).
              --barge-in says whether the MIC may interrupt: full (energy +
              speech), speech (words only, noise can't), off (nothing does —
              the mic is paused while the agent speaks). `b` cycles it live.
              In a terminal, `t` opens a prompt for typed messages: Return
              sends each line, Esc goes back to the single keys.

          natter narrate <tool> <input-json>
              Print the approval line a tool-permission ask would be announced
              with — the deterministic one, and the on-device narrator's, so
              phrasing can be swept without driving a voice session.

          natter trace <validate|query|timeline|stats|kinds|convert-legacy>
              Inspect a JSONL flight-recorder trace. `natter trace help` for
              the subcommands.

          natter canvas-check [listener|runaway|media|all] [--offscreen]
              Containment checks for the display canvas (ADR 0019) that need
              a real 127.0.0.1 listener, a runaway page or (media) a real
              window; --offscreen moves that window off every display. Run through
              scripts/verify-canvas.sh. Exits 1 if a check fails.

        EXAMPLES:
          natter speak "Hello from Apple speech synthesis"
          natter narrate Bash '{"command":"sudo rm -rf ~/Library/Caches/x"}'
          natter speak "Round trip test" --out /tmp/tts.caf
          natter transcribe /tmp/tts.caf --api modern
          natter listen --api classic
        """)
    }
}

/// Pulls `--name value` options and positional arguments out of an argument list.
struct Options {
    var positional: [String] = []
    var named: [String: String] = [:]

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let a = args[i]
            if a.hasPrefix("--") {
                let key = String(a.dropFirst(2))
                if i + 1 < args.count {
                    named[key] = args[i + 1]
                    i += 2
                } else {
                    named[key] = ""
                    i += 1
                }
            } else {
                positional.append(a)
                i += 1
            }
        }
    }
}
