//
//  DNSParseError.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Why the parser refused a message. The cases carry no payload: a name or a
/// byte from the message never reaches a log line or an error description,
/// so an error is safe to log as it is.
public enum DNSParseError: Error, Sendable, Equatable, CaseIterable {
    /// The message has no bytes.
    case empty
    /// The message is longer than ``DNSLimits/maximumMessageLength``.
    case oversizeMessage
    /// A field or section runs past the end of the message.
    case truncated
    /// QDCOUNT is above ``DNSLimits/maximumQuestionCount``.
    case tooManyQuestions
    /// The record counts add up to more than ``DNSLimits/maximumRecordCount``.
    case tooManyRecords
    /// The header counts need more bytes than the message holds.
    case countExceedsLength
    /// A name is longer than ``DNSLimits/maximumNameLength`` on the wire,
    /// or follows more than ``DNSLimits/maximumPointerHops`` pointers.
    case nameTooLong
    /// A label length byte uses the reserved `01` or `10` top bits.
    case reservedLabelType
    /// A compression pointer targets its own position or a later one.
    case forwardPointer
    /// A compression pointer targets the header.
    case invalidPointer
    /// RDLENGTH does not fit the record type or its contents.
    case invalidRDataLength
    /// An OPT record sits outside the additional section or has a non-root owner,
    /// or OPT is the type of the question.
    case misplacedOPT
    /// The message holds more than one OPT record.
    case duplicateOPT
    /// Bytes remain after the last record.
    case trailingBytes
}
