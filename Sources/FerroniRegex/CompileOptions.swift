/// The pattern syntax used to compile a regular expression.
///
/// The cases mirror ferroni's `Syntax` enum. ``Syntax/oniguruma`` is the
/// default and the syntax most patterns written for Ruby, TextMate or
/// Oniguruma expect.
public enum Syntax: UInt32, Sendable, Hashable, CaseIterable {
    /// Oniguruma syntax (default).
    case oniguruma = 0
    /// Plain text: no metacharacters.
    case asis = 1
    /// POSIX Basic Regular Expressions.
    case posixBasic = 2
    /// POSIX Extended Regular Expressions.
    case posixExtended = 3
    /// Emacs regex syntax.
    case emacs = 4
    /// grep syntax.
    case grep = 5
    /// GNU regex syntax.
    case gnuRegex = 6
    /// Java regex syntax.
    case java = 7
    /// Perl regex syntax.
    case perl = 8
    /// Perl-NG regex syntax.
    case perlNG = 9
    /// Ruby regex syntax.
    case ruby = 10
    /// Python regex syntax.
    case python = 11
}

/// Options applied when a ``Regex`` is compiled.
///
/// The defaults compile the pattern exactly as ferroni's `Regex::new`
/// does.
public struct CompileOptions: Sendable, Hashable {
    /// Ignore case while matching.
    public var caseInsensitive: Bool
    /// Let `.` match a newline.
    public var dotMatchesNewline: Bool
    /// Match `^` and `$` at every line boundary when `true`, only at input
    /// boundaries when `false`, and keep the syntax default when `nil`.
    public var multiLineAnchors: Bool?
    /// Extended mode: ignore whitespace and `#` comments in the pattern.
    public var extended: Bool
    /// Capture unnamed groups even when the pattern also has named groups.
    ///
    /// The Oniguruma, Ruby and Perl-NG syntaxes capture only named groups
    /// of a pattern that has any; the other syntaxes capture all groups.
    /// Setting this to `true` makes every group capturable.
    public var capturesUnnamedGroups: Bool
    /// Apply ferroni's conservative backtracking rewrites.
    ///
    /// This can change how much work a search does, but not which text a
    /// successful search matches.
    public var optimizeBacktracking: Bool
    /// Refuse to compile a pattern that ferroni's backtracking check flags.
    public var rejectBacktrackingRisks: Bool
    /// The pattern syntax.
    public var syntax: Syntax

    public init(
        caseInsensitive: Bool = false,
        dotMatchesNewline: Bool = false,
        multiLineAnchors: Bool? = nil,
        extended: Bool = false,
        capturesUnnamedGroups: Bool = false,
        optimizeBacktracking: Bool = false,
        rejectBacktrackingRisks: Bool = false,
        syntax: Syntax = .oniguruma,
    ) {
        self.caseInsensitive = caseInsensitive
        self.dotMatchesNewline = dotMatchesNewline
        self.multiLineAnchors = multiLineAnchors
        self.extended = extended
        self.capturesUnnamedGroups = capturesUnnamedGroups
        self.optimizeBacktracking = optimizeBacktracking
        self.rejectBacktrackingRisks = rejectBacktrackingRisks
        self.syntax = syntax
    }
}
