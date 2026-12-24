import CFerroni
public import Foundation

/// An indexed archive of scanner programs compiled by another process.
///
/// A ``Scanner/PatternCache`` exports its compiled patterns with
/// ``Scanner/PatternCache/exportPrecompiled()``. Opening the archive checks
/// only its header and index; programs are decoded and validated one at a
/// time, when a scanner misses the cache. Attach it with
/// ``Scanner/PatternCache/addPrecompiled(_:)``.
///
/// Use archives from a trusted producer: validation checks structure, bounds
/// and corruption, not whether a program implements the pattern text it
/// claims to.
public final class PrecompiledPatterns: @unchecked Sendable {
    let handle: OpaquePointer

    /// Opens a precompiled archive.
    ///
    /// - Throws: ``RegexError`` when the archive is unsupported, malformed,
    ///   over a resource limit, or not portable.
    public init(data: Data) throws {
        var error = Ferroni.emptyError()
        let handle = data.withUnsafeBytes { buffer in
            ferroni_ffi_precompiled_patterns_from_bytes(
                buffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                buffer.count,
                &error,
            )
        }
        guard let handle else {
            throw Ferroni.takeError(&error)
                ?? RegexError(
                    kind: .internalError,
                    code: 0,
                    message: "ferroni returned no precompiled archive",
                )
        }
        self.handle = handle
    }

    deinit {
        ferroni_ffi_precompiled_patterns_free(handle)
    }

    /// Number of indexed programs, including ones not decoded yet.
    public var count: Int {
        Int(ferroni_ffi_precompiled_patterns_len(handle))
    }

    /// Whether the archive indexes no programs.
    public var isEmpty: Bool {
        ferroni_ffi_precompiled_patterns_is_empty(handle)
    }
}

extension Scanner.PatternCache {
    /// Exports the cache's compiled patterns as a precompiled archive.
    ///
    /// Patterns compiled with process-local callouts are omitted. Missing and
    /// runtime-resolved patterns compile normally in the receiving process.
    ///
    /// - Throws: ``RegexError`` when a format resource bound is exceeded.
    public func exportPrecompiled() throws -> Data {
        var error = Ferroni.emptyError()
        var bytes = Ferroni.emptyString()
        let result = ferroni_ffi_scanner_pattern_cache_export_precompiled(
            handle,
            &bytes,
            &error,
        )
        guard result == 0 else {
            ferroni_ffi_string_free(bytes)
            throw Ferroni.takeError(&error)
                ?? RegexError(
                    kind: .internalError,
                    code: 0,
                    message: "ferroni could not export the pattern cache",
                )
        }
        guard let data = bytes.data, bytes.length > 0 else {
            ferroni_ffi_string_free(bytes)
            return Data()
        }
        // Ownership of `bytes` moves to the returned Data, so it is not freed
        // here. The deallocator receives only the pointer and length, while
        // releasing the Rust buffer also needs its capacity, so it captures
        // the whole value instead.
        let ownedBytes = bytes
        return Data(
            bytesNoCopy: UnsafeMutableRawPointer(data),
            count: bytes.length,
            deallocator: .custom { _, _ in ferroni_ffi_string_free(ownedBytes) },
        )
    }

    /// Attaches `patterns` so cache misses decode instead of compile.
    ///
    /// Existing compiled patterns stay in use. Several archives are consulted
    /// in the order they were added; an absent, incompatible or corrupt entry
    /// falls back to the next archive and then to the compiler.
    public func addPrecompiled(_ patterns: PrecompiledPatterns) {
        _ = ferroni_ffi_scanner_pattern_cache_add_precompiled(handle, patterns.handle)
    }

    /// Removes attached archives. Decoded patterns and existing scanners stay.
    public func clearPrecompiled() {
        ferroni_ffi_scanner_pattern_cache_clear_precompiled(handle)
    }
}
