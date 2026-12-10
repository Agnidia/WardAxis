//
//  URLFilterDatabaseTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import URLFilterDatabaseCore

/// A private directory per test, removed with the value.
private final class Workspace: Sendable {
    let directory: URL
    
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("url-filter-database-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    
    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
    
    func write(_ data: Data, as name: String = "policy.json") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
    
    func write(_ policy: SecurityPolicy) throws -> URL {
        try write(SchemaCodec.encode(policy))
    }
    
    var output: URL {
        directory.appendingPathComponent("input.txtpb")
    }
}

private func policy(
    mode: PolicyMode = .enforce,
    defaultAction: PolicyAction = .allow,
    rules: [(PolicyAction, [String]?)]
) -> SecurityPolicy {
    SecurityPolicy(
        identifier: "url-filter-database-test",
        revision: 2,
        mode: mode,
        defaultAction: defaultAction,
        rules: rules.enumerated().map { index, rule in
            PolicyRule(
                identifier: "r\(index)",
                priority: 100,
                enabled: true,
                audit: false,
                action: rule.0,
                match: rule.1.map { PolicyMatch(destinationHosts: $0) } ?? PolicyMatch(transport: .tcp)
            )
        }
    )
}

@Suite("Keyword database text")
struct KeywordDatabaseTextTests {
    @Test
    func `One row per keyword in Apple's layout`() {
        #expect(KeywordDatabaseText.render(["example.com", "example2.com"]) == """
        rows {
          keyword: "example.com"
          value: "1"
        }
        rows {
          keyword: "example2.com"
          value: "1"
        }
        
        """)
    }
    
    @Test
    func `No keyword gives no row`() {
        #expect(KeywordDatabaseText.render([]) == "")
    }
    
    @Test(arguments: [
        ("plain.example", "plain.example"),
        ("a\"b", "a\\\"b"),
        ("a'b", "a\\'b"),
        ("a\\b", "a\\\\b"),
        ("a\nb", "a\\nb"),
        ("a\rb", "a\\rb"),
        ("a\tb", "a\\tb"),
        ("a\u{0}b", "a\\000b"),
        ("a\u{1F}b", "a\\037b"),
        ("a\u{7F}b", "a\\177b"),
        ("é", "\\303\\251")
    ])
    func `Bytes that text format does not carry as is are escaped`(_ keyword: String, _ expected: String) {
        #expect(KeywordDatabaseText.escaped(keyword) == expected)
    }
    
    @Test
    func `A keyword cannot end its string or start another field`() {
        let text = KeywordDatabaseText.render(["x\"\n  value: \"0\"\n}\nrows {\n  keyword: \"y"])
        
        #expect(text.split(separator: "\n").count == 4)
        #expect(text.filter { $0 == "\n" }.count == 4)
    }
}

@Suite("URL filter database")
struct URLFilterDatabaseBuilderTests {
    @Test
    func `A policy gives one row per keyword, sorted, with the wildcard stripped`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(policy(rules: [(.deny, ["zeta.example", "*.alpha.example"]), (.deny, ["alpha.example"])]))
        
        let database = try URLFilterDatabaseBuilder.build(policyFile: file)
        
        #expect(database.keywordCount == 2)
        #expect(database.text == KeywordDatabaseText.render(["alpha.example", "zeta.example"]))
        #expect(database.skippedRuleCount == 0)
        #expect(database.defaultDenyNotExpressible == false)
    }
    
    @Test
    func `The rows are the keywords the app's prefilter holds`() throws {
        let workspace = try Workspace()
        let policy = policy(rules: [(.deny, ["ads.example", "*.tracker.example"]), (.allow, ["ok.example"])])
        let file = try workspace.write(policy)
        
        let database = try URLFilterDatabaseBuilder.build(policyFile: file)
        let prefilter = try #require(URLFilterPrefilter(keywords: URLFilterKeywords.compile(policy).keywords))
        
        #expect(database.text.contains("keyword: \"ads.example\""))
        #expect(database.text.contains("keyword: \"tracker.example\""))
        #expect(!database.text.contains("ok.example"))
        #expect(prefilter.contains("ads.example") && prefilter.contains("tracker.example"))
    }
    
    @Test
    func `A deny rule without hosts and a default deny are reported`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(policy(defaultAction: .deny, rules: [(.deny, ["ads.example"]), (.deny, nil)]))
        
        let database = try URLFilterDatabaseBuilder.build(policyFile: file)
        
        #expect(database.skippedRuleCount == 1)
        #expect(database.defaultDenyNotExpressible)
    }
    
    @Test
    func `The example policy blocks the demo host and nothing else`() throws {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PIR/policy.example.json")
        
        let database = try URLFilterDatabaseBuilder.build(policyFile: example)
        
        #expect(database.text == KeywordDatabaseText.render(["blocked.wardaxis.test"]))
    }
    
    @Test
    func `A missing file is refused`() throws {
        let workspace = try Workspace()
        
        #expect(throws: URLFilterDatabaseFailure.policyAbsent) {
            try URLFilterDatabaseBuilder.build(policyFile: workspace.directory.appendingPathComponent("absent.json"))
        }
    }
    
    @Test(arguments: ["not json", "{}", "{\"schema\": \"wardaxis.security-policy\", \"schemaVersion\": 999, \"body\": {}}"])
    func `A document the reader refuses fails the build`(_ text: String) throws {
        let workspace = try Workspace()
        let file = try workspace.write(Data(text.utf8))
        
        do {
            _ = try URLFilterDatabaseBuilder.build(policyFile: file)
            Issue.record("the document was accepted")
        } catch {
            guard case .policyRefused = error else {
                Issue.record("wrong failure")
                return
            }
        }
    }
    
    @Test
    func `A document over the size bound fails the build`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(Data(repeating: UInt8(ascii: " "), count: SchemaLimits.maximumDocumentSize + 1))
        
        #expect(throws: URLFilterDatabaseFailure.policyRefused(.tooLarge)) {
            try URLFilterDatabaseBuilder.build(policyFile: file)
        }
    }
    
    @Test
    func `An audit policy, a policy with no deny host and a default deny alone fail the build`() throws {
        let workspace = try Workspace()
        let cases = [
            policy(mode: .audit, rules: [(.deny, ["ads.example"])]),
            policy(rules: [(.allow, ["ok.example"])]),
            policy(defaultAction: .deny, rules: [(.deny, nil)])
        ]
        
        for candidate in cases {
            let file = try workspace.write(candidate)
            #expect(throws: URLFilterDatabaseFailure.noKeywords) {
                try URLFilterDatabaseBuilder.build(policyFile: file)
            }
        }
    }
    
    @Test
    func `A refusal names no host, path or byte`() {
        let messages = [
            URLFilterDatabaseFailure.policyAbsent,
            .noKeywords,
            .keywordsOverBound,
            .policyRefused(.tooLarge),
            .policyRefused(.unreadable),
            .policyRefused(.invalid(.malformed))
        ].map(\.message)
        
        #expect(messages == [
            "policy file not found",
            "policy has no host to block",
            "policy has too many keywords",
            "policy file too large",
            "policy file unreadable",
            "policy refused: malformed"
        ])
    }
}

@Suite("URL filter database command")
struct URLFilterDatabaseCommandTests {
    private static func run(_ arguments: [String]) -> (status: Int32, lines: [String]) {
        var lines: [String] = []
        let status = URLFilterDatabaseCommand.run(arguments: arguments) { lines.append($0) }
        return (status, lines)
    }
    
    @Test
    func `A valid policy writes the database and exits zero`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(policy(rules: [(.deny, ["ads.example"])]))
        
        let result = Self.run([file.path, workspace.output.path])
        
        #expect(result.status == 0)
        #expect(result.lines == ["URLFilterDatabase: wrote 1 keywords"])
        #expect(try String(contentsOf: workspace.output, encoding: .utf8) == KeywordDatabaseText.render(["ads.example"]))
    }
    
    @Test
    func `A refused document exits nonzero and writes nothing`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(Data("{\"schema\":".utf8))
        
        let result = Self.run([file.path, workspace.output.path])
        
        #expect(result.status == 1)
        #expect(result.lines.count == 1)
        #expect(result.lines.first?.hasPrefix("URLFilterDatabase: refused, ") == true)
        #expect(!FileManager.default.fileExists(atPath: workspace.output.path))
    }
    
    @Test
    func `A policy with no keyword exits nonzero and keeps an existing output`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(policy(mode: .audit, rules: [(.deny, ["ads.example"])]))
        try Data("previous".utf8).write(to: workspace.output)
        
        let result = Self.run([file.path, workspace.output.path])
        
        #expect(result.status == 1)
        #expect(try String(contentsOf: workspace.output, encoding: .utf8) == "previous")
    }
    
    @Test
    func `The output is overwritten in one step`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(policy(rules: [(.deny, ["ads.example"])]))
        try Data("previous".utf8).write(to: workspace.output)
        
        #expect(Self.run([file.path, workspace.output.path]).status == 0)
        #expect(try String(contentsOf: workspace.output, encoding: .utf8) == KeywordDatabaseText.render(["ads.example"]))
    }
    
    @Test
    func `An unwritable output exits nonzero`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(policy(rules: [(.deny, ["ads.example"])]))
        
        let result = Self.run([file.path, workspace.directory.appendingPathComponent("missing/input.txtpb").path])
        
        #expect(result.status == 1)
        #expect(result.lines == ["URLFilterDatabase: output not written"])
    }
    
    @Test
    func `A warning is printed for a skipped rule and a default deny`() throws {
        let workspace = try Workspace()
        let file = try workspace.write(policy(defaultAction: .deny, rules: [(.deny, ["ads.example"]), (.deny, nil)]))
        
        let result = Self.run([file.path, workspace.output.path])
        
        #expect(result.status == 0)
        #expect(result.lines.count == 3)
        #expect(result.lines.contains { $0.contains("1 deny rules have no host") })
        #expect(result.lines.contains { $0.contains("default deny is not enforced") })
    }
    
    @Test(arguments: [[], ["only-one"], ["a", "b", "c"]] as [[String]])
    func `The wrong number of arguments prints the usage and exits with 2`(_ arguments: [String]) {
        let result = Self.run(arguments)
        
        #expect(result.status == 2)
        #expect(result.lines == [URLFilterDatabaseCommand.usage])
    }
}
