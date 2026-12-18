//
//  PrivateFileMode.swift
//
//  Created on 18.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// POSIX modes for the files and directories that hold a policy, a consent record or a prefilter.
///
/// Owner-only: no other user on the device may read what the app decided, or replace it. Every
/// store creates with these modes and sets them again where an existing item could keep a wider one.
public enum PrivateFileMode {
    /// Read and write for the owner only.
    public static let file = 0o600
    /// Read, write and search for the owner only.
    public static let directory = 0o700
}
