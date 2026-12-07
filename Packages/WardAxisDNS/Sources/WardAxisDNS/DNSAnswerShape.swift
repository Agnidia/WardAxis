//
//  DNSAnswerShape.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// TB10: a matching ID and question tie a response to its query, not its answers to the
/// question. Each answer record of an A or AAAA answer must have the question's class and be
/// the asked type or a CNAME on the alias chain, or a DNAME or RRSIG covering it, so no other
/// record reaches the client or the cache. The work is bounded (ADR 0035 D7).
enum DNSAnswerShape {
    /// Throws ``DNSExchangeRejection/unexpectedAnswer``; other question types pass unchecked.
    static func validate(_ message: DNSMessage) throws(DNSExchangeRejection) {
        guard let question = message.question, question.type == .a || question.type == .aaaa else {
            return
        }
        let answers = message.answers
        guard !answers.isEmpty else {
            return
        }
        // A real answer has one DNAME; the cap bounds the suffix walk below.
        guard answers.count(where: { $0.type == .dname }) <= DNSProxyLimits.maximumAliases else {
            throw .unexpectedAnswer
        }
        
        let owners = answers.map(\.name.foldedWireLabels)
        let chain = aliasChain(from: question.name.foldedWireLabels, answers: answers, owners: owners)
        let coveringDNAMEs = coveringDNAMEOwners(answers: answers, owners: owners, chain: chain)
        
        for (record, owner) in zip(answers, owners) {
            guard record.recordClass == question.recordClass else {
                throw .unexpectedAnswer
            }
            let accepted = switch record.type {
            case question.type, .cname: chain.contains(owner)
            case .dname: coveringDNAMEs.contains(owner)
            case .rrsig: chain.contains(owner) || coveringDNAMEs.contains(owner)
            default: false
            }
            guard accepted else {
                throw .unexpectedAnswer
            }
        }
    }
    
    /// The question name and every CNAME target reachable from it, case-folded. Each name
    /// enters the walk once, so loops end and the work is linear in the answer count.
    private static func aliasChain(from start: [UInt8], answers: [DNSResourceRecord], owners: [[UInt8]]) -> Set<[UInt8]> {
        var targets: [[UInt8]: [[UInt8]]] = [:]
        for (record, owner) in zip(answers, owners) where record.type == .cname {
            if case .cname(let target) = record.data {
                targets[owner, default: []].append(target.foldedWireLabels)
            }
        }
        var chain: Set<[UInt8]> = [start]
        var pending = [start]
        while let name = pending.popLast() {
            for target in targets[name] ?? [] where chain.insert(target).inserted {
                pending.append(target)
            }
        }
        return chain
    }
    
    /// DNAME owners equal to or above a chain name, on label boundaries (`example.com` does
    /// not cover `evil-example.com`); a root DNAME never covers. Only suffixes as long as a
    /// DNAME owner are hashed, so a crafted chain cannot make this step expensive.
    private static func coveringDNAMEOwners(answers: [DNSResourceRecord], owners: [[UInt8]], chain: Set<[UInt8]>) -> Set<[UInt8]> {
        var candidates: Set<ArraySlice<UInt8>> = []
        var lengths: Set<Int> = []
        for (record, owner) in zip(answers, owners) where record.type == .dname && !owner.isEmpty {
            candidates.insert(owner[...])
            lengths.insert(owner.count)
        }
        guard let shortest = lengths.min() else {
            return []
        }
        var covering: Set<[UInt8]> = []
        for name in chain {
            // Step by whole labels, so every suffix starts on a label boundary.
            var index = 0
            while name.count - index >= shortest {
                if lengths.contains(name.count - index) {
                    let suffix = name[index...]
                    if candidates.contains(suffix) {
                        covering.insert(Array(suffix))
                    }
                }
                index += 1 + Int(name[index])
            }
        }
        return covering
    }
}
