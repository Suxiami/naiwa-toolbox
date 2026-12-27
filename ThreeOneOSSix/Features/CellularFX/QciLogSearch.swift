import Foundation

// TODO(localization): page copy is Chinese-only for now, matching CarrierFX.

/// Read-only search for QCI / 5QI mentions inside on-device logs.
///
/// There is no public or private API that returns QCI to a normally signed
/// app (CellularInfo's headers declare QoS types but no selector returns
/// them). The only on-device trace is whatever CommCenter/baseband chose
/// to write into sysdiagnose / crash-reporter logs, so this scans
/// `Library/Logs/CrashReporter` through the existing sandbox grant and
/// reports matching lines with context. Finding nothing proves nothing:
/// the value may simply never have been logged, or the log may be in a
/// compressed format this plain-text scan cannot read.
///
/// Safety bounds: read-only (grant writable=false, files opened O_RDONLY
/// via FileHandle), fixed root path, file-count / per-file-size / total-
/// bytes / match-count caps, wall-clock deadline, cooperative cancel.
/// Results live in memory only; copying is an explicit user action.
enum QciLogSearch {
    static let rootPath = "/private/var/mobile/Library/Logs/CrashReporter"

    struct Match: Identifiable {
        let id = UUID()
        let fileName: String
        let lineNumber: Int
        let context: String
    }

    struct Outcome {
        var matches: [Match] = []
        var filesScanned = 0
        var filesSkipped = 0
        var bytesScanned: Int64 = 0
        var cancelled = false
        var grantFailed = false
        var truncated = false
        /// Files that existed at enumeration time but could not be opened
        /// (grant pulled mid-scan by cache invalidation / LRU eviction /
        /// connection reset, or plain permission loss). Any nonzero count
        /// makes the result incomplete: "no matches" must not be read as
        /// "logs contain no QCI".
        var filesOpenFailed = 0
        var incomplete: Bool { filesOpenFailed > 0 }
    }

    // Bounds. Logs can be hundreds of MB across thousands of files; the
    // caps keep a scan to a few seconds and bounded memory.
    private static let maxFiles = 400
    private static let maxFileBytes: Int64 = 32 * 1024 * 1024
    private static let maxTotalBytes: Int64 = 256 * 1024 * 1024
    private static let maxMatches = 200
    private static let deadlineSeconds: TimeInterval = 30
    private static let chunkBytes = 256 * 1024
    private static let contextRadius = 160

    /// Patterns are deliberately narrow: a bare "qci" substring matches
    /// unrelated identifiers, so require a separator or digit nearby.
    private static let pattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\b(?:qci|5qi)\s*[:=]?\s*\d{1,3}\b|\b(?:qci|5qi)[:=]"#)

    static func run(isCancelled: @escaping () -> Bool) -> Outcome {
        var outcome = Outcome()
        let deadline = Date().addingTimeInterval(deadlineSeconds)

        let handle = SandboxAccess.grant(path: rootPath, writable: false)
        guard handle >= 0 else {
            outcome.grantFailed = true
            return outcome
        }
        defer { SandboxAccess.release(handle) }

        let (files, enumerationFailures) = candidateFiles(
            deadline: deadline, isCancelled: isCancelled
        )
        outcome.filesOpenFailed += enumerationFailures
        for file in files {
            if isCancelled() || Date() > deadline {
                outcome.cancelled = isCancelled()
                outcome.truncated = true
                break
            }
            if outcome.filesScanned >= maxFiles
                || outcome.bytesScanned >= maxTotalBytes
                || outcome.matches.count >= maxMatches {
                outcome.truncated = true
                break
            }
            guard file.size <= maxFileBytes else {
                outcome.filesSkipped += 1
                continue
            }
            scan(file: file, into: &outcome, deadline: deadline, isCancelled: isCancelled)
        }
        return outcome
    }

    private struct Candidate {
        let path: String
        let name: String
        let size: Int64
        let modified: Date
    }

    /// Newest first (a fresh sysdiagnose is the interesting one), bounded
    /// walk: depth 3, at most 2000 entries considered.
    private static func candidateFiles(
        deadline: Date,
        isCancelled: () -> Bool
    ) -> (files: [Candidate], enumerationFailures: Int) {
        var result: [Candidate] = []
        var enumerationFailures = 0
        var stack: [(path: String, depth: Int)] = [(rootPath, 0)]
        var considered = 0
        let fm = FileManager.default
        while let (dir, depth) = stack.popLast() {
            if isCancelled() || Date() > deadline || considered > 2000 { break }
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else {
                // A directory we cannot list (grant lost mid-walk) means
                // part of the log tree was never seen.
                enumerationFailures += 1
                continue
            }
            for name in names {
                considered += 1
                if considered > 2000 { break }
                let path = dir + "/" + name
                // Never follow symlinks: a planted link must not pull the
                // scan outside the log root.
                if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
                    continue
                }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if depth < 3 { stack.append((path, depth + 1)) }
                    continue
                }
                let attrs = try? fm.attributesOfItem(atPath: path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                let modified = attrs?[.modificationDate] as? Date ?? .distantPast
                result.append(Candidate(path: path, name: name, size: size, modified: modified))
            }
        }
        return (result.sorted { $0.modified > $1.modified }, enumerationFailures)
    }

    private static func scan(file: Candidate, into outcome: inout Outcome,
                             deadline: Date, isCancelled: () -> Bool) {
        guard let regex = pattern else {
            outcome.filesSkipped += 1
            return
        }
        guard let handle = FileHandle(forReadingAtPath: file.path) else {
            // Existed at enumeration, unreadable now: grant was pulled
            // mid-scan or permission was lost. Mark incomplete instead of
            // silently skipping like an oversized file.
            outcome.filesOpenFailed += 1
            return
        }
        defer { try? handle.close() }
        outcome.filesScanned += 1

        // Stream in chunks with a carry-over tail so a match split across
        // chunk boundaries is still found; line numbers are approximate
        // for binary-ish logs (counted on \n in decoded text).
        var carry = ""
        var lineBase = 1
        while outcome.matches.count < maxMatches {
            if isCancelled() || Date() > deadline {
                outcome.cancelled = isCancelled()
                outcome.truncated = true
                return
            }
            let data = handle.readData(ofLength: chunkBytes)
            if data.isEmpty { break }
            outcome.bytesScanned += Int64(data.count)
            // Lossy UTF-8: compressed/binary sections decode to replacement
            // characters and simply produce no matches.
            let text = carry + String(decoding: data, as: UTF8.self)
            let nsText = text as NSString
            let matches = regex.matches(in: text,
                                        range: NSRange(location: 0, length: nsText.length))
            for match in matches {
                if outcome.matches.count >= maxMatches { break }
                let start = max(0, match.range.location - contextRadius)
                let end = min(nsText.length, match.range.location + match.range.length + contextRadius)
                let context = nsText.substring(with: NSRange(location: start, length: end - start))
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                let prefix = nsText.substring(to: match.range.location)
                let line = lineBase + prefix.filter { $0 == "\n" }.count
                // Carry-over overlap can re-find the same match; dedupe.
                let duplicate = outcome.matches.contains {
                    $0.fileName == file.name && $0.lineNumber == line && $0.context == context
                }
                if !duplicate {
                    outcome.matches.append(Match(fileName: file.name,
                                                 lineNumber: line,
                                                 context: context))
                }
            }
            // Keep the last 512 chars as carry; advance the line base by
            // the newlines that fall out of the window.
            let keep = 512
            if nsText.length > keep {
                let dropped = nsText.substring(to: nsText.length - keep)
                lineBase += dropped.filter { $0 == "\n" }.count
                carry = nsText.substring(from: nsText.length - keep)
            } else {
                carry = text
            }
        }
    }
}
