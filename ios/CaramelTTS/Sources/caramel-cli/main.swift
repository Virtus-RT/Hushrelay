import CaramelTTS
import Foundation

@main
struct CaramelCLI {
    static func usage() -> String {
        """
        Usage: caramel-cli [--weights DIR] [--voice caramel-2-female|caramel-2-male]
                           [--tone normal|thinking|happy|excited|serious|shout]
                           [--seed N] [--steps N] [--stream] [--answer] -o out.wav "text"
        """
    }

    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        var weights = ProcessInfo.processInfo.environment["CARAMEL_WEIGHTS"]
            ?? FileManager.default.currentDirectoryPath + "/weights"
        var voice = "caramel-2-female"
        var tone = CaramelTone.normal
        var seed: UInt64 = 697
        var steps: Int?
        var output: String?
        var streaming = false
        var answer = false
        var textParts: [String] = []

        var index = 0
        while index < args.count {
            let arg = args[index]
            func value() throws -> String {
                guard index + 1 < args.count else { throw CaramelError.missingResource(arg) }
                index += 1
                return args[index]
            }
            switch arg {
            case "--weights": weights = try value()
            case "--voice": voice = try value()
            case "--tone":
                let raw = try value()
                guard let parsed = CaramelTone(rawValue: raw) else { throw CaramelError.unknownTone(raw) }
                tone = parsed
            case "--seed": seed = UInt64(try value()) ?? 697
            case "--steps": steps = Int(try value())
            case "-o", "--output": output = try value()
            case "--answer": answer = true
            case "--stream": streaming = true
            case "-h", "--help":
                print(usage())
                return
            default:
                textParts.append(arg)
            }
            index += 1
        }
        let text = textParts.joined(separator: " ")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            FileHandle.standardError.write(Data((usage() + "\n").utf8))
            exit(2)
        }

        if answer {
            print(try LocalReply.answer(in: URL(fileURLWithPath: weights), prompt: text, history: []))
            return
        }
        let started = Date()
        let engine = try CaramelEngine(weightsDirectory: URL(fileURLWithPath: weights))
        let loaded = Date()
        let audio: CaramelAudio
        if streaming {
            audio = try engine.streamedSamples(text: text, voice: voice, tone: tone, seed: seed, steps: steps ?? 7)
        } else {
            audio = try engine.generate(text: text, voice: voice, tone: tone, seed: seed, steps: steps ?? 16)
        }
        let finished = Date()

        let outURL = URL(fileURLWithPath: output ?? "caramel-swift.wav")
        try CaramelWAV.pcm24(audio.samples, rate: audio.sampleRate).write(to: outURL)
        let loadSeconds = String(format: "%.2f", loaded.timeIntervalSince(started))
        let generateSeconds = String(format: "%.2f", finished.timeIntervalSince(loaded))
        print("Saved \(outURL.path) (\(String(format: "%.2f", audio.duration))s audio; loaded \(loadSeconds)s, made \(generateSeconds)s)")
    }
}
