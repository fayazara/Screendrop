import Darwin
import Foundation
import Testing
@testable import Screendrop

/// JSON as agents send it, and the server's side of a conversation over a real socket.
@Suite(.serialized) struct AgentProtocolTests {
    @Test func patchesFollowTheStandard() {
        // From RFC 7386's own table.
        let cases: [(JSONValue, JSONValue, JSONValue)] = [
            (["a": "b"], ["a": "c"], ["a": "c"]),
            (["a": "b"], ["b": "c"], ["a": "b", "b": "c"]),
            (["a": "b", "b": "c"], ["a": .null], ["b": "c"]),
            (["a": ["b"]], ["a": "c"], ["a": "c"]),
            (["a": ["b": "c"]], ["a": ["b": "d", "c": .null]], ["a": ["b": "d"]]),
            (["a": [["b": "c"]]], ["a": [1]], ["a": [1]]),
            (["a": "foo"], "bar", "bar"),
            ([1, 2], ["a": "b", "c": .null], ["a": "b"]),
            ([:], ["a": ["bb": ["ccc": .null]]], ["a": ["bb": [:]]]),
        ]
        for (target, patch, result) in cases { #expect(target.merging(patch) == result) }
    }

    @Test func numbersAndLines() throws {
        let line = try (["id": 7, "half": 0.5, "text": "a\nb", "yes": true] as JSONValue).encodedLine()
        #expect(String(decoding: line, as: UTF8.self) == #"{"half":0.5,"id":7,"text":"a\nb","yes":true}"# + "\n")
    }

    /// Sends lines to a session the way the relay does and reads its answers.
    private func converse(_ lines: [String], answers: Int) async throws -> [JSONValue] {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
        let client = FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        let connection = AgentConnection(fd: ends[0])
        let session = AgentSession(connection: connection)
        connection.onMessage = { message in DispatchQueue.main.async { session.handle(message) } }
        connection.start()
        defer { connection.close() }
        try client.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))

        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(ends[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return try await Task.detached {
            var received = Data()
            while received.count(where: { $0 == 0x0A }) < answers {
                guard let chunk = try client.read(upToCount: 1), !chunk.isEmpty else { break }
                received.append(chunk)
            }
            return try received.split(separator: 0x0A).map { try JSONDecoder().decode(JSONValue.self, from: $0) }
        }.value
    }

    @Test func aConversation() async throws {
        let answers = try await converse([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":"two","method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"no/such/method"}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_recording","arguments":{"recording":"missing"}}}"#,
        ], answers: 4)
        #expect(answers.map { $0["id"] } == [1, "two", 3, 4], "in order, and nothing for a notification")
        #expect(answers.first?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(answers[1]["result"]?["tools"]?.arrayValue?.count == AgentTools.definitions.count)
        #expect(answers[2]["error"]?["code"]?.intValue == -32601)
        #expect(answers[3]["result"]?["isError"] == true, "a tool that fails says so in its result")
    }

    @Test func nonsenseIsRefusedAndTheConversationGoesOn() async throws {
        let answers = try await converse(["{ nonsense", "", #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#], answers: 2)
        #expect(answers.contains { $0["error"]?["code"]?.intValue == -32700 } && answers.contains { $0["id"] == 1 })
    }

    @Test func anUnknownVersionGetsTheNewest() async throws {
        let answers = try await converse([#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#], answers: 1)
        #expect(answers.first?["result"]?["protocolVersion"]?.stringValue == AgentServer.protocolVersions[0])
    }
}
