import Foundation

enum TokenSpeedIngestionMode: Equatable, Sendable {
    case baseline
    case live
}

struct TokenSpeedLogRecord: Sendable {
    let timestamp: Date
    let ordinal: UInt64?
    let threadID: String?
    let kind: TokenSpeedLogKind
}

enum TokenSpeedLogKind: Sendable {
    case metadata(parentThreadID: String?, agentName: String?)
    case context(turnID: String?, rootTurnID: String?, model: String)
    case started(turnID: String, rootTurnID: String?)
    case finished(turnID: String, rootTurnID: String?)
    case usage(turnID: String, rootTurnID: String?, responseID: String?,
               counts: TokenSpeedTotals?, turnTotals: TokenSpeedTotals?)
    case legacy
}

/// A selective decoder for just the rollout fields needed by the live meter.
/// User messages, assistant text, tool arguments, base instructions, and paths
/// are never decoded into the meter's model or used for display names.
enum TokenSpeedLogParser {
    static func parse(_ line: Data) -> TokenSpeedLogRecord? {
        guard !line.isEmpty else { return nil }
        return (try? JSONDecoder().decode(Envelope.self, from: line))?.record
    }

    private struct Envelope: Decodable {
        let record: TokenSpeedLogRecord?

        private enum Keys: String, CodingKey { case type, timestamp, ordinal, payload }

        init(from decoder: any Decoder) throws {
            let envelope = try decoder.container(keyedBy: Keys.self)
            let type = try envelope.decode(String.self, forKey: .type)
            guard ["session_meta", "turn_context", "event_msg", "token_usage_record"].contains(type) else {
                record = nil
                return
            }
            let payload = try envelope.nestedContainer(keyedBy: Payload.self, forKey: .payload)
            let event = payload.string(.type)
            guard type != "event_msg" || ["task_started", "task_complete", "turn_aborted", "token_count"].contains(event ?? "") else {
                record = nil
                return
            }
            let dateString = try envelope.decode(String.self, forKey: .timestamp)
            guard let timestamp = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(dateString))
                ?? (try? Date.ISO8601FormatStyle().parse(dateString))
            else {
                record = nil
                return
            }
            var threadID = payload.string(.threadID)
            let attribution = try? payload.nestedContainer(keyedBy: Payload.self, forKey: .attribution)
            let rootTurnID = payload.string(.rootTurnID) ?? attribution?.string(.rootTurnID)
            let turnID = payload.string(.turnID) ?? attribution?.string(.turnID)
            let kind: TokenSpeedLogKind
            switch (type, event) {
            case ("session_meta", _):
                threadID = payload.string(.id) ?? threadID
                let source = try? payload.nestedContainer(keyedBy: Payload.self, forKey: .source)
                let subagent = try? source?.nestedContainer(keyedBy: Payload.self, forKey: .subagent)
                let spawn = try? subagent?.nestedContainer(keyedBy: Payload.self, forKey: .threadSpawn)
                kind = .metadata(
                    parentThreadID: payload.string(.parentThreadID) ?? spawn?.string(.parentThreadID),
                    agentName: payload.string(.agentNickname) ?? spawn?.string(.agentNickname) ?? spawn?.string(.agentRole)
                )
            case ("turn_context", _):
                guard let model = payload.string(.model) else { record = nil; return }
                kind = .context(turnID: turnID, rootTurnID: rootTurnID, model: model)
            case ("token_usage_record", _):
                guard let turnID else { record = nil; return }
                kind = .usage(turnID: turnID, rootTurnID: rootTurnID, responseID: payload.string(.responseID),
                              counts: payload.counts(.usage), turnTotals: payload.counts(.turnTotals))
            case ("event_msg", "task_started"):
                guard let turnID else { record = nil; return }
                kind = .started(turnID: turnID, rootTurnID: rootTurnID)
            case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"):
                guard let turnID else { record = nil; return }
                kind = .finished(turnID: turnID, rootTurnID: rootTurnID)
            case ("event_msg", "token_count"):
                // A legacy/cumulative record has no response identity. It is
                // intentionally not used for speed or counted as a turn total.
                guard let info = try? payload.nestedContainer(keyedBy: Payload.self, forKey: .info),
                      info.contains(.lastTokenUsage)
                else { record = nil; return }
                kind = .legacy
            default:
                record = nil
                return
            }
            record = TokenSpeedLogRecord(timestamp: timestamp, ordinal: try? envelope.decode(UInt64.self, forKey: .ordinal),
                                         threadID: threadID, kind: kind)
        }
    }
}

private enum Payload: String, CodingKey {
    case type, id, source, subagent, model, usage
    case threadID = "thread_id"
    case turnID = "turn_id"
    case rootTurnID = "root_turn_id"
    case parentThreadID = "parent_thread_id"
    case threadSpawn = "thread_spawn"
    case agentNickname = "agent_nickname"
    case agentRole = "agent_role"
    case attribution = "turn_attribution"
    case responseID = "response_id"
    case info
    case lastTokenUsage = "last_token_usage"
    case turnTotals = "turn_token_usage"
    case input = "input_tokens"
    case cached = "cached_input_tokens"
    case output = "output_tokens"
}

private extension KeyedDecodingContainer<Payload> {
    func string(_ key: Payload) -> String? {
        guard let value = try? decode(String.self, forKey: key), !value.isEmpty, value.utf8.count <= 512 else { return nil }
        return value
    }

    func counts(_ key: Payload) -> TokenSpeedTotals? {
        guard let counts = try? nestedContainer(keyedBy: Payload.self, forKey: key),
              let input = try? counts.decode(Int64.self, forKey: .input),
              let cached = try? counts.decode(Int64.self, forKey: .cached),
              let output = try? counts.decode(Int64.self, forKey: .output),
              cached >= 0, input >= cached, output >= 0
        else { return nil }
        return TokenSpeedTotals(inputTokens: input - cached, cachedInputTokens: cached, outputTokens: output)
    }
}
