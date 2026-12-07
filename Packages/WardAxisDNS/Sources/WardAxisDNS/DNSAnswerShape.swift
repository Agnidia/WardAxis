//
//  DNSAnswerShape.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The answer-section shape an A or AAAA response may have.
///
/// Trust boundary TB10: the ID and the question prove a response belongs to its query, not
/// that its answers belong to the question. Without this check an AAAA query could be
/// answered with A records, or with records of an unrelated owner, and the proxy would
/// forward them and cache them under the AAAA key. Every answer record must therefore be
/// the asked type or an alias on the question's alias chain, or a DNAME or RRSIG that covers
/// that chain, and it must have the question's class. Authority, additional and the
/// response code are not part of the shape: an NXDOMAIN or NODATA answer has an empty
/// answer section and passes.
///
/// The cost is bounded by the parser's record cap. The alias chain is linear in the answer
/// count. DNAME coverage is the only other loop, and it is capped by
/// ``DNSProxyLimits/maximumAliases`` DNAME records and by a length filter, so it hashes at
/// most that many suffixes of at most 255 bytes per chain name.
enum DNSAnswerShape {
    /// Throws ``DNSExchangeRejection/unexpectedAnswer`` when an answer record does not fit.
    /// A question of another type, or no question, is not checked.
    static func validate(_ message: DNSMessage) throws(DNSExchangeRejection) {
        guard let question = message.question, question.type == .a || question.type == .aaaa else {
            return
        }
        let answers = message.answers
        guard !answers.isEmpty else {
            return
        }
        // A real answer holds at most one DNAME. Refusing a flood here keeps the suffix
        // walk below out of reach of a response built to make it expensive.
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
    
    /// The question name and every name a CNAME chain leads to from it, case-folded.
    ///
    /// Aliases are indexed once by owner and walked breadth-first, and a name enters the
    /// walk once, so this step is linear in the answer count whatever order the records
    /// arrive in or however they loop. The parser caps the answer count.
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
    
    /// The owners of the DNAME records that are an ancestor of, or equal to, a chain name.
    /// Names compare on label boundaries, so `evil-example.com` is no descendant of
    /// `example.com`. A DNAME at the root would rewrite every name, so it never covers.
    ///
    /// A suffix is hashed only when its length is the length of some DNAME owner, so the
    /// hashing is at most the DNAME count (at most ``DNSProxyLimits/maximumAliases``, which
    /// the caller enforces) per chain name, each of at most 255 bytes. The length test and
    /// the label stepping are constant work per label.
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
            // Each step drops one leading label, so every suffix starts on a label boundary.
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
