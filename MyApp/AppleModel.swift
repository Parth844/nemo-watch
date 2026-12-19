import Foundation
import FoundationModels

/// Apple Intelligence's Private Cloud Compute model (watchOS 27): free, private, no NVIDIA key.
/// Nemo's tools are bridged in through Foundation Models' Tool API, so it can check weather,
/// Health, set timers and use memory just like the NVIDIA models.
enum AppleModel {
    static let id = "apple-pcc"

    /// True once the watch's Apple Intelligence is ready (it reports "not ready" while preparing).
    static var isAvailable: Bool {
        if #available(watchOS 27.0, *) { return PrivateCloudComputeLanguageModel().isAvailable }
        return false
    }

    static var statusText: String {
        guard #available(watchOS 27.0, *) else { return "Needs watchOS 27" }
        switch PrivateCloudComputeLanguageModel().availability {
        case .available: return "Ready"
        case .unavailable(.systemNotReady): return "Getting ready"
        case .unavailable(.deviceNotEligible): return "Not eligible"
        default: return "Unavailable"
        }
    }

    /// Streams an answer, reporting tool use like NIMClient does.
    static func stream(messages: [ChatMessage], language: AppLanguage, useTools: Bool,
                       memories: [String]?) -> AsyncThrowingStream<NIMClient.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard #available(watchOS 27.0, *) else {
                    continuation.finish(throwing: NIMError.overloaded); return
                }
                let model = PrivateCloudComputeLanguageModel()
                guard model.isAvailable else { continuation.finish(throwing: NIMError.overloaded); return }

                var definitions: [[String: Any]] = useTools ? Tools.definitions : []
                if memories != nil { definitions += Tools.memoryDefinitions }
                let tools: [any Tool] = definitions.compactMap { NemoTool(definition: $0) { continuation.yield(.tool($0)) } }
                let session = LanguageModelSession(model: model, tools: tools,
                                                   instructions: NIMClient.systemPrompt(language, tools: useTools, memories: memories))
                do {
                    var sent = ""
                    for try await snapshot in session.streamResponse(to: prompt(from: messages)) {
                        let full = snapshot.content
                        if full.count > sent.count, full.hasPrefix(sent) {
                            continuation.yield(.text(String(full.dropFirst(sent.count))))
                        } else if full != sent {
                            continuation.yield(.text(full)) // rare rewrite; show the new text
                        }
                        sent = full
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One non-streamed answer (meeting notes, Devanagari rewrite).
    static func complete(system: String, user: String, examples: [(String, String)]) async throws -> String {
        guard #available(watchOS 27.0, *) else { throw NIMError.overloaded }
        let model = PrivateCloudComputeLanguageModel()
        guard model.isAvailable else { throw NIMError.overloaded }
        let shots = examples.map { "Input: \($0.0)\nOutput: \($0.1)" }.joined(separator: "\n\n")
        let session = LanguageModelSession(model: model, instructions: shots.isEmpty ? system : "\(system)\n\nExamples:\n\(shots)")
        do {
            return try await session.respond(to: user).content
        } catch {
            throw map(error)
        }
    }

    /// The conversation as one prompt: earlier turns for context, then the latest question.
    private static func prompt(from messages: [ChatMessage]) -> String {
        let turns = messages.suffix(12)
        guard turns.count > 1 else { return turns.last?.modelText ?? "" }
        let earlier = turns.dropLast().map { ($0.role == .user ? "User: " : "Nemo: ") + $0.modelText }.joined(separator: "\n")
        return "Conversation so far:\n\(earlier)\n\nUser: \(turns.last?.modelText ?? "")"
    }

    /// Busy, rate-limited or quota-capped: treat as overloaded so Nemo falls back to NVIDIA.
    private static func map(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if #available(watchOS 27.0, *), let modelError = error as? LanguageModelError {
            switch modelError {
            case .rateLimited, .timeout: return NIMError.overloaded
            default: return NIMError.http(0, modelError.localizedDescription)
            }
        }
        return NIMError.overloaded
    }
}

/// One of Nemo's tools, described to Apple's model with a schema built from the same JSON
/// definition sent to NVIDIA, and run through the same `Tools.run`.
@available(watchOS 27.0, *)
struct NemoTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema
    let onUse: @Sendable (String) -> Void

    init?(definition: [String: Any], onUse: @escaping @Sendable (String) -> Void) {
        guard let function = definition["function"] as? [String: Any],
              let name = function["name"] as? String,
              let description = function["description"] as? String else { return nil }
        let params = function["parameters"] as? [String: Any] ?? [:]
        let properties = params["properties"] as? [String: [String: Any]] ?? [:]
        let required = Set(params["required"] as? [String] ?? [])
        let fields: [DynamicGenerationSchema.Property] = properties.sorted { $0.key < $1.key }.map { key, spec in
            let schema: DynamicGenerationSchema
            if let choices = spec["enum"] as? [String] {
                schema = DynamicGenerationSchema(name: "\(name)_\(key)", anyOf: choices)
            } else if spec["type"] as? String == "number" {
                schema = DynamicGenerationSchema(type: Double.self)
            } else {
                schema = DynamicGenerationSchema(type: String.self)
            }
            return .init(name: key, description: spec["description"] as? String, schema: schema,
                         isOptional: !required.contains(key))
        }
        guard let schema = try? GenerationSchema(root: DynamicGenerationSchema(name: "\(name)_arguments", properties: fields),
                                                 dependencies: []) else { return nil }
        self.name = name
        self.description = description
        self.parameters = schema
        self.onUse = onUse
    }

    @concurrent nonisolated func call(arguments: GeneratedContent) async throws -> String {
        onUse(name)
        return await Tools.run(name, arguments: arguments.jsonString)
    }
}
