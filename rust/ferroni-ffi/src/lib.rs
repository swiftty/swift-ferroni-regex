//! C ABI bridge for the [`ferroni`] regex engine.
//!
//! The Swift wrapper in `swift-ferroni` is the intended client. Every
//! function is `extern "C"`, every offset is a UTF-8 byte offset and every
//! heap value handed to C is released by one of the `*_free` functions.
//!
//! Rust panics must never unwind into C, so each entry point runs its body
//! through [`std::panic::catch_unwind`] and reports a panic as an error.

// The pointer-validity and ownership contract is documented once in
// include/ferroni_ffi.h instead of being repeated on every extern function.
#![allow(clippy::missing_safety_doc)]

use std::any::Any;
use std::borrow::Cow;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use std::slice;
use std::str;
use std::time::Duration;

use ferroni::oniguruma::{
    ONIG_OPTION_CAPTURE_GROUP, ONIG_OPTION_EXTEND, ONIG_OPTION_IGNORECASE, ONIG_OPTION_MULTILINE,
    ONIG_OPTION_NEGATE_SINGLELINE, ONIG_OPTION_SINGLELINE, OnigOptionType,
};
use ferroni::scanner::{PrecompiledError, PrecompiledPatterns};
use ferroni::{
    Captures, Match, OnigString, Regex, RegexBuilder, RegexError, Scanner, ScannerConfig,
    ScannerFindOptions, ScannerMatch, ScannerPatternCache, SearchOptions, Syntax,
};

// === Error kinds (keep in sync with ferroni_ffi.h) ===

const ERROR_NONE: u32 = 0;
const ERROR_SYNTAX: u32 = 1;
const ERROR_TIME_LIMIT: u32 = 2;
const ERROR_RETRY_LIMIT: u32 = 3;
const ERROR_MATCH_STACK_LIMIT: u32 = 4;
const ERROR_MEMORY: u32 = 5;
const ERROR_INVALID_ARGUMENT: u32 = 6;
const ERROR_INTERNAL: u32 = 7;
const ERROR_OTHER: u32 = 8;
const ERROR_PANIC: u32 = 9;
const ERROR_PRECOMPILED: u32 = 10;

// === FFI types ===

/// Owned UTF-8 buffer. An empty string has a NULL data pointer.
#[repr(C)]
pub struct FerroniFFIString {
    data: *mut u8,
    length: usize,
    capacity: usize,
}

impl FerroniFFIString {
    const fn empty() -> Self {
        Self {
            data: ptr::null_mut(),
            length: 0,
            capacity: 0,
        }
    }

    fn from_bytes(mut bytes: Vec<u8>) -> Self {
        if bytes.is_empty() {
            return Self::empty();
        }
        let result = Self {
            data: bytes.as_mut_ptr(),
            length: bytes.len(),
            capacity: bytes.capacity(),
        };
        std::mem::forget(bytes);
        result
    }

    fn from_string(value: String) -> Self {
        Self::from_bytes(value.into_bytes())
    }
}

/// One match or capture group. `matched` is false when a group did not
/// participate in the match.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct FerroniFFIRange {
    start: usize,
    end: usize,
    matched: bool,
}

impl FerroniFFIRange {
    const fn none() -> Self {
        Self {
            start: 0,
            end: 0,
            matched: false,
        }
    }

    fn from_match(m: Match<'_>) -> Self {
        Self::from_bounds(m.start(), m.end())
    }

    fn from_bounds(start: usize, end: usize) -> Self {
        Self {
            start,
            end,
            matched: true,
        }
    }
}

/// Owned array of ranges.
#[repr(C)]
pub struct FerroniFFIRanges {
    data: *mut FerroniFFIRange,
    length: usize,
    capacity: usize,
}

impl FerroniFFIRanges {
    const fn empty() -> Self {
        Self {
            data: ptr::null_mut(),
            length: 0,
            capacity: 0,
        }
    }

    fn from_vec(mut values: Vec<FerroniFFIRange>) -> Self {
        let result = Self {
            data: values.as_mut_ptr(),
            length: values.len(),
            capacity: values.capacity(),
        };
        std::mem::forget(values);
        result
    }
}

/// One capture group of a scanner match.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct FerroniFFICaptureIndex {
    start: usize,
    end: usize,
    length: usize,
}

/// Owned array of capture groups.
#[repr(C)]
pub struct FerroniFFICaptures {
    data: *mut FerroniFFICaptureIndex,
    length: usize,
    capacity: usize,
}

impl FerroniFFICaptures {
    const fn empty() -> Self {
        Self {
            data: ptr::null_mut(),
            length: 0,
            capacity: 0,
        }
    }

    fn from_vec(mut values: Vec<FerroniFFICaptureIndex>) -> Self {
        let result = Self {
            data: values.as_mut_ptr(),
            length: values.len(),
            capacity: values.capacity(),
        };
        std::mem::forget(values);
        result
    }
}

/// kind == 0 means no error. `code` is the original Oniguruma code.
#[repr(C)]
pub struct FerroniFFIError {
    kind: u32,
    code: i32,
    message: FerroniFFIString,
}

/// Options for compiling a pattern.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct FerroniFFICompileOptions {
    case_insensitive: bool,
    dot_matches_newline: bool,
    /// -1 keeps the syntax default, 0 disables, 1 enables.
    multi_line_anchors: i32,
    extended: bool,
    capture_group: bool,
    optimize_backtracking: bool,
    reject_backtracking_risks: bool,
    syntax: u32,
}

impl Default for FerroniFFICompileOptions {
    fn default() -> Self {
        Self {
            case_insensitive: false,
            dot_matches_newline: false,
            multi_line_anchors: -1,
            extended: false,
            capture_group: false,
            optimize_backtracking: false,
            reject_backtracking_risks: false,
            syntax: 0,
        }
    }
}

/// Per-search limits and the start offset.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct FerroniFFISearchOptions {
    start: usize,
    timeout_millis: u64,
    has_timeout: bool,
    retry_limit_in_match: u64,
    has_retry_limit_in_match: bool,
    retry_limit_in_search: u64,
    has_retry_limit_in_search: bool,
    match_stack_limit: u32,
    has_match_stack_limit: bool,
}

/// Options for compiling a scanner's pattern set.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct FerroniFFIScannerConfig {
    case_insensitive: bool,
    dot_matches_newline: bool,
    /// -1 keeps the syntax default, 0 disables, 1 enables.
    multi_line_anchors: i32,
    extended: bool,
    captures_unnamed_groups: bool,
    optimize_backtracking: bool,
    syntax: u32,
    prefilter: bool,
    prefilter_warmup: u32,
}

impl Default for FerroniFFIScannerConfig {
    fn default() -> Self {
        Self {
            case_insensitive: false,
            dot_matches_newline: false,
            multi_line_anchors: -1,
            extended: false,
            // vscode-oniguruma's default.
            captures_unnamed_groups: true,
            optimize_backtracking: false,
            syntax: 0,
            prefilter: true,
            prefilter_warmup: 32,
        }
    }
}

/// Compiled pattern plus the capture names resolved once at compile time.
pub struct FerroniFFIRegex {
    regex: Regex,
    capture_names: Vec<Option<String>>,
}

/// Multi-pattern scanner.
pub struct FerroniFFIScanner {
    scanner: Scanner,
    /// The text of the last UTF-16 search, kept so repeated searches over one
    /// text do not rebuild `OnigString`'s offset tables.
    utf16_text: Option<OnigString>,
}

/// Compiled patterns shared between scanners.
pub struct FerroniFFIScannerPatternCache {
    cache: ScannerPatternCache,
}

/// Indexed archive of scanner programs exported by a pattern cache.
pub struct FerroniFFIPrecompiledPatterns {
    patterns: PrecompiledPatterns,
}

// === Helpers ===

unsafe fn clear_error(error: *mut FerroniFFIError) {
    if !error.is_null() {
        // SAFETY: the caller promises a valid, writable pointer.
        unsafe {
            error.write(FerroniFFIError {
                kind: ERROR_NONE,
                code: 0,
                message: FerroniFFIString::empty(),
            });
        }
    }
}

unsafe fn set_error(error: *mut FerroniFFIError, kind: u32, code: i32, message: impl Into<String>) {
    if !error.is_null() {
        let message = FerroniFFIString::from_string(message.into());
        // SAFETY: the caller promises a valid, writable pointer. The previous
        // value is expected to be empty; the Swift side zero-initializes it.
        unsafe {
            error.write(FerroniFFIError {
                kind,
                code,
                message,
            });
        }
    }
}

fn error_kind(error: &RegexError) -> u32 {
    match error {
        RegexError::Syntax { .. } => ERROR_SYNTAX,
        RegexError::TimeLimitOver => ERROR_TIME_LIMIT,
        RegexError::RetryLimitInMatchOver | RegexError::RetryLimitInSearchOver => ERROR_RETRY_LIMIT,
        RegexError::MatchStackLimitOver => ERROR_MATCH_STACK_LIMIT,
        RegexError::Memory => ERROR_MEMORY,
        RegexError::InvalidArgument => ERROR_INVALID_ARGUMENT,
        RegexError::InternalBug { .. } | RegexError::NotInitialized => ERROR_INTERNAL,
        _ => ERROR_OTHER,
    }
}

unsafe fn set_regex_error(error: *mut FerroniFFIError, value: RegexError) {
    // SAFETY: forwarded from the caller's contract.
    unsafe { set_error(error, error_kind(&value), value.code(), value.to_string()) };
}

unsafe fn set_precompiled_error(error: *mut FerroniFFIError, value: PrecompiledError) {
    // SAFETY: forwarded from the caller's contract.
    unsafe { set_error(error, ERROR_PRECOMPILED, 0, value.to_string()) };
}

fn panic_message(payload: Box<dyn Any + Send>) -> String {
    if let Some(message) = payload.downcast_ref::<&str>() {
        (*message).to_owned()
    } else if let Some(message) = payload.downcast_ref::<String>() {
        message.clone()
    } else {
        "Rust panic in ferroni-ffi".to_owned()
    }
}

/// Runs `body`, turning a panic into an error instead of unwinding into C.
unsafe fn guard<T>(error: *mut FerroniFFIError, fallback: T, body: impl FnOnce() -> T) -> T {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(value) => value,
        Err(payload) => {
            let message = panic_message(payload);
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_PANIC, 0, message) };
            fallback
        }
    }
}

/// Borrows `length` bytes as UTF-8. A zero length is the empty string even
/// when `data` is NULL.
unsafe fn str_from_raw<'a>(data: *const u8, length: usize) -> Result<&'a str, String> {
    if length == 0 {
        return Ok("");
    }
    if data.is_null() {
        return Err("text pointer is null".to_owned());
    }
    // SAFETY: the caller promises data points to `length` readable bytes.
    let bytes = unsafe { slice::from_raw_parts(data, length) };
    str::from_utf8(bytes).map_err(|error| format!("input is not valid UTF-8: {error}"))
}

fn validate_start(text: &str, start: usize) -> Result<(), String> {
    if start > text.len() {
        return Err(format!(
            "start offset {start} is past the end of the text ({} bytes)",
            text.len()
        ));
    }
    if !text.is_char_boundary(start) {
        return Err(format!("start offset {start} is not on a UTF-8 boundary"));
    }
    Ok(())
}

fn search_options_from(options: Option<&FerroniFFISearchOptions>) -> SearchOptions {
    let mut result = SearchOptions::new();
    let Some(options) = options else {
        return result;
    };
    if options.has_timeout {
        result = result.timeout(Duration::from_millis(options.timeout_millis));
    }
    if options.has_retry_limit_in_match {
        result = result.retry_limit_in_match(options.retry_limit_in_match);
    }
    if options.has_retry_limit_in_search {
        result = result.retry_limit_in_search(options.retry_limit_in_search);
    }
    if options.has_match_stack_limit {
        result = result.match_stack_limit(options.match_stack_limit);
    }
    result
}

fn start_from(options: Option<&FerroniFFISearchOptions>) -> usize {
    options.map_or(0, |options| options.start)
}

/// Splits the concatenated pattern blob back into `count` UTF-8 patterns.
unsafe fn pattern_list_from_raw<'a>(
    patterns: *const u8,
    patterns_length: usize,
    pattern_starts: *const usize,
    pattern_count: usize,
) -> Result<Vec<&'a str>, String> {
    // SAFETY: the caller passes patterns_length readable bytes.
    let blob = unsafe { str_from_raw(patterns, patterns_length) }?;
    if pattern_count == 0 {
        return Ok(Vec::new());
    }
    if pattern_starts.is_null() {
        return Err("pattern starts pointer is null".to_owned());
    }
    // SAFETY: the caller passes pattern_count + 1 readable offsets.
    let starts = unsafe { slice::from_raw_parts(pattern_starts, pattern_count + 1) };
    let mut result = Vec::with_capacity(pattern_count);
    for index in 0..pattern_count {
        let start = starts[index];
        let end = starts[index + 1];
        if start > end {
            return Err(format!("pattern {index} has an end before its start"));
        }
        let pattern = blob.get(start..end).ok_or_else(|| {
            format!("pattern {index} is out of bounds or not on a UTF-8 boundary")
        })?;
        result.push(pattern);
    }
    Ok(result)
}

/// Turns the C scanner configuration into ferroni's config and the
/// backtracking-optimization choice.
fn scanner_config_from(config: &FerroniFFIScannerConfig) -> (ScannerConfig, bool) {
    let mut options = OnigOptionType::NONE;
    if config.case_insensitive {
        options |= ONIG_OPTION_IGNORECASE;
    }
    if config.dot_matches_newline {
        options |= ONIG_OPTION_MULTILINE;
    }
    if config.multi_line_anchors >= 0 {
        if config.multi_line_anchors == 0 {
            options &= !ONIG_OPTION_NEGATE_SINGLELINE;
            options |= ONIG_OPTION_SINGLELINE;
        } else {
            options |= ONIG_OPTION_NEGATE_SINGLELINE;
            options &= !ONIG_OPTION_SINGLELINE;
        }
    }
    if config.extended {
        options |= ONIG_OPTION_EXTEND;
    }
    if config.captures_unnamed_groups {
        options |= ONIG_OPTION_CAPTURE_GROUP;
    }
    let scanner_config = ScannerConfig::default()
        .options(options)
        .syntax(syntax_from(config.syntax))
        .prefilter(config.prefilter)
        .prefilter_warmup(config.prefilter_warmup);
    (scanner_config, config.optimize_backtracking)
}

/// Writes the search result to the out parameters. `result` is None when the
/// Rust side panicked (the error is already set), Some(None) for no match and
/// Some(Some(match)) for a match.
///
/// `out_captures` may hold the allocation of an earlier search; it is reused
/// so callers can keep one buffer across searches. On no match it is left
/// untouched.
unsafe fn finish_scanner_search(
    result: Option<Option<ScannerMatch>>,
    out_index: *mut usize,
    out_captures: *mut FerroniFFICaptures,
) -> i32 {
    match result {
        None => -1,
        Some(None) => 0,
        Some(Some(found)) => {
            if !out_index.is_null() {
                // SAFETY: the caller passes a writable pointer.
                unsafe { out_index.write(found.index) };
            }
            if !out_captures.is_null() {
                // SAFETY: the caller passes a writable pointer to a value it
                // owns until ferroni_ffi_captures_free.
                let captures = unsafe { &mut *out_captures };
                let mut values = if captures.data.is_null() {
                    Vec::new()
                } else {
                    // SAFETY: a non-empty buffer came from a previous call
                    // through FerroniFFICaptures::from_vec and has not been
                    // freed since.
                    unsafe {
                        Vec::from_raw_parts(captures.data, captures.length, captures.capacity)
                    }
                };
                values.clear();
                values.extend(
                    found
                        .captures()
                        .iter()
                        .map(|capture| FerroniFFICaptureIndex {
                            start: capture.start,
                            end: capture.end,
                            length: capture.length,
                        }),
                );
                // SAFETY: the caller passes a writable pointer.
                unsafe { out_captures.write(FerroniFFICaptures::from_vec(values)) };
            }
            1
        }
    }
}

/// Runs `search` on a live scanner, turning a panic into -1.
unsafe fn scanner_search(
    scanner: *mut FerroniFFIScanner,
    error: *mut FerroniFFIError,
    out_index: *mut usize,
    out_captures: *mut FerroniFFICaptures,
    search: impl FnOnce(&mut FerroniFFIScanner) -> Option<ScannerMatch>,
) -> i32 {
    let Some(scanner) = (unsafe { scanner.as_mut() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "scanner handle is null") };
        return -1;
    };
    // SAFETY: forwarded from the caller's contract.
    let result = unsafe { guard(error, None, || Some(search(scanner))) };
    // SAFETY: forwarded from the caller's contract.
    unsafe { finish_scanner_search(result, out_index, out_captures) }
}

/// Runs `search` with the `OnigString` of `text`, rebuilding it only when the
/// text changed since the last UTF-16 search.
fn with_utf16_string<R>(
    scanner: &mut FerroniFFIScanner,
    text: &str,
    search: impl FnOnce(&mut Scanner, &OnigString) -> R,
) -> R {
    let FerroniFFIScanner {
        scanner,
        utf16_text,
    } = scanner;
    if utf16_text
        .as_ref()
        .is_none_or(|string| string.content() != text)
    {
        *utf16_text = Some(OnigString::new(text));
    }
    search(
        scanner,
        utf16_text.as_ref().expect("OnigString was just set"),
    )
}

fn syntax_from(value: u32) -> Syntax {
    match value {
        1 => Syntax::Asis,
        2 => Syntax::PosixBasic,
        3 => Syntax::PosixExtended,
        4 => Syntax::Emacs,
        5 => Syntax::Grep,
        6 => Syntax::GnuRegex,
        7 => Syntax::Java,
        8 => Syntax::Perl,
        9 => Syntax::PerlNg,
        10 => Syntax::Ruby,
        11 => Syntax::Python,
        _ => Syntax::Oniguruma,
    }
}

fn char_len(text: &str, at: usize) -> usize {
    text[at..].chars().next().map_or(0, char::len_utf8)
}

/// Walks the matches of a search the way ferroni's own iterators do,
/// including the empty-match rule, but starting at an arbitrary byte offset.
struct MatchWalker<'t> {
    text: &'t str,
    position: usize,
    last_was_empty: bool,
    finished: bool,
}

impl<'t> MatchWalker<'t> {
    fn new(text: &'t str, start: usize) -> Self {
        Self {
            text,
            position: start,
            last_was_empty: false,
            finished: false,
        }
    }

    fn next<T>(
        &mut self,
        mut search: impl FnMut(usize) -> Result<Option<T>, RegexError>,
        bounds: impl Fn(&T) -> (usize, usize),
    ) -> Result<Option<T>, RegexError> {
        loop {
            if self.finished || self.position > self.text.len() {
                self.finished = true;
                return Ok(None);
            }
            let Some(item) = search(self.position)? else {
                self.finished = true;
                return Ok(None);
            };
            let (start, end) = bounds(&item);

            if start == end {
                if self.last_was_empty {
                    if self.position >= self.text.len() {
                        self.finished = true;
                        return Ok(None);
                    }
                    self.position += char_len(self.text, self.position);
                    self.last_was_empty = false;
                    continue;
                }
                self.last_was_empty = true;
            } else {
                self.last_was_empty = false;
            }

            self.position = end;
            if start == end {
                if end >= self.text.len() {
                    self.finished = true;
                } else {
                    self.position += char_len(self.text, end);
                    self.last_was_empty = false;
                }
            }
            return Ok(Some(item));
        }
    }
}

fn match_bounds(m: &Match<'_>) -> (usize, usize) {
    (m.start(), m.end())
}

fn captures_bounds(caps: &Captures<'_>) -> (usize, usize) {
    caps.get(0).map_or((0, 0), |m| (m.start(), m.end()))
}

// === Memory management ===

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_string_free(string: FerroniFFIString) {
    if string.data.is_null() {
        return;
    }
    // SAFETY: the pointer came from FerroniFFIString::from_string and is
    // released exactly once.
    drop(unsafe { Vec::from_raw_parts(string.data, string.length, string.capacity) });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_ranges_free(ranges: *mut FerroniFFIRanges) {
    if ranges.is_null() {
        return;
    }
    // SAFETY: the caller passes a pointer it received from this library.
    let value = unsafe { ranges.read() };
    if !value.data.is_null() {
        // SAFETY: the array was created by FerroniFFIRanges::from_vec.
        drop(unsafe { Vec::from_raw_parts(value.data, value.length, value.capacity) });
    }
    // SAFETY: the caller's storage is valid; reset it so a second free is a no-op.
    unsafe { ranges.write(FerroniFFIRanges::empty()) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_captures_free(captures: *mut FerroniFFICaptures) {
    if captures.is_null() {
        return;
    }
    // SAFETY: the caller passes a pointer it received from this library.
    let value = unsafe { captures.read() };
    if !value.data.is_null() {
        // SAFETY: the array was created by FerroniFFICaptures::from_vec.
        drop(unsafe { Vec::from_raw_parts(value.data, value.length, value.capacity) });
    }
    // SAFETY: the caller's storage is valid; reset it so a second free is a no-op.
    unsafe { captures.write(FerroniFFICaptures::empty()) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_error_free(error: *mut FerroniFFIError) {
    if error.is_null() {
        return;
    }
    // SAFETY: the caller passes a pointer to a live error value.
    let value = unsafe { error.read() };
    // SAFETY: the message is owned by this error.
    unsafe { ferroni_ffi_string_free(value.message) };
    // SAFETY: reset the caller's storage so a second free is a no-op.
    unsafe {
        error.write(FerroniFFIError {
            kind: ERROR_NONE,
            code: 0,
            message: FerroniFFIString::empty(),
        });
    }
}

// === Compilation ===

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_new(
    pattern: *const u8,
    pattern_length: usize,
    options: *const FerroniFFICompileOptions,
    error: *mut FerroniFFIError,
) -> *mut FerroniFFIRegex {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };

    if pattern.is_null() && pattern_length != 0 {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "pattern pointer is null") };
        return ptr::null_mut();
    }
    // SAFETY: the caller passes pattern_length readable bytes.
    let pattern = match unsafe { str_from_raw(pattern, pattern_length) } {
        Ok(pattern) => pattern,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return ptr::null_mut();
        }
    };
    // SAFETY: a non-null pointer comes from the caller and is readable.
    let options = if options.is_null() {
        FerroniFFICompileOptions::default()
    } else {
        unsafe { *options }
    };

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, ptr::null_mut(), || {
            let mut builder = RegexBuilder::new(pattern)
                .case_insensitive(options.case_insensitive)
                .dot_matches_newline(options.dot_matches_newline)
                .extended(options.extended)
                .capture_group(options.capture_group)
                .optimize_backtracking(options.optimize_backtracking)
                .reject_backtracking_risks(options.reject_backtracking_risks)
                .syntax_mode(syntax_from(options.syntax));
            if options.multi_line_anchors >= 0 {
                builder = builder.multi_line_anchors(options.multi_line_anchors != 0);
            }
            match builder.build() {
                Ok(regex) => {
                    let capture_names = regex
                        .capture_names()
                        .map(|name| name.map(str::to_owned))
                        .collect();
                    Box::into_raw(Box::new(FerroniFFIRegex {
                        regex,
                        capture_names,
                    }))
                }
                Err(value) => {
                    // SAFETY: forwarded from the caller's contract.
                    set_regex_error(error, value);
                    ptr::null_mut()
                }
            }
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_free(regex: *mut FerroniFFIRegex) {
    if regex.is_null() {
        return;
    }
    // SAFETY: the pointer came from ferroni_ffi_regex_new and is freed once.
    drop(unsafe { Box::from_raw(regex) });
}

// === Pattern metadata ===

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_capture_count(regex: *const FerroniFFIRegex) -> usize {
    // SAFETY: the caller promises a live handle.
    unsafe { regex.as_ref() }.map_or(0, |regex| regex.capture_names.len())
}

/// Writes a borrowed view of the name of `index`. The bytes stay valid until
/// the regex handle is freed, so nothing is copied or allocated here.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_capture_name(
    regex: *const FerroniFFIRegex,
    index: usize,
    out_name: *mut *const u8,
    out_name_length: *mut usize,
) -> bool {
    let name = unsafe { regex.as_ref() }
        .and_then(|regex| regex.capture_names.get(index))
        .and_then(|name| name.as_deref());
    if !out_name.is_null() {
        // SAFETY: the caller passes a writable pointer.
        unsafe { out_name.write(name.map_or(ptr::null(), |name| name.as_ptr())) };
    }
    if !out_name_length.is_null() {
        // SAFETY: the caller passes a writable pointer.
        unsafe { out_name_length.write(name.map_or(0, str::len)) };
    }
    name.is_some()
}

// === Searching ===

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_is_match(
    regex: *const FerroniFFIRegex,
    text: *const u8,
    text_length: usize,
    options: *const FerroniFFISearchOptions,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(regex) = (unsafe { regex.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "regex handle is null") };
        return -1;
    };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };
    let options_ref = unsafe { options.as_ref() };
    let start = start_from(options_ref);
    if let Err(message) = validate_start(text, start) {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
        return -1;
    }
    let search = search_options_from(options_ref);

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, -1, || {
            match regex.regex.is_match_at_with(text, start, search) {
                Ok(true) => 1,
                Ok(false) => 0,
                Err(value) => {
                    // SAFETY: forwarded from the caller's contract.
                    set_regex_error(error, value);
                    -1
                }
            }
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_find(
    regex: *const FerroniFFIRegex,
    text: *const u8,
    text_length: usize,
    options: *const FerroniFFISearchOptions,
    out_match: *mut FerroniFFIRange,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(regex) = (unsafe { regex.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "regex handle is null") };
        return -1;
    };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };
    let options_ref = unsafe { options.as_ref() };
    let start = start_from(options_ref);
    if let Err(message) = validate_start(text, start) {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
        return -1;
    }
    let search = search_options_from(options_ref);

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, -1, || {
            let result = regex.regex.find_at_with(text, start, search);
            match result {
                Ok(Some(value)) => {
                    if !out_match.is_null() {
                        // SAFETY: the caller passes a writable pointer.
                        out_match.write(FerroniFFIRange::from_match(value));
                    }
                    1
                }
                Ok(None) => {
                    if !out_match.is_null() {
                        // SAFETY: the caller passes a writable pointer.
                        out_match.write(FerroniFFIRange::none());
                    }
                    0
                }
                Err(value) => {
                    // SAFETY: forwarded from the caller's contract.
                    set_regex_error(error, value);
                    -1
                }
            }
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_find_all(
    regex: *const FerroniFFIRegex,
    text: *const u8,
    text_length: usize,
    options: *const FerroniFFISearchOptions,
    out_ranges: *mut FerroniFFIRanges,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(regex) = (unsafe { regex.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "regex handle is null") };
        return -1;
    };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };
    let options_ref = unsafe { options.as_ref() };
    let start = start_from(options_ref);
    if let Err(message) = validate_start(text, start) {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
        return -1;
    }
    let search = search_options_from(options_ref);

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, -1, || {
            let mut walker = MatchWalker::new(text, start);
            let mut ranges = Vec::new();
            loop {
                match walker.next(
                    |position| regex.regex.find_at_with(text, position, search),
                    match_bounds,
                ) {
                    Ok(Some(value)) => ranges.push(FerroniFFIRange::from_match(value)),
                    Ok(None) => break,
                    Err(value) => {
                        // SAFETY: forwarded from the caller's contract.
                        set_regex_error(error, value);
                        return -1;
                    }
                }
            }
            if !out_ranges.is_null() {
                // SAFETY: the caller passes a writable pointer.
                out_ranges.write(FerroniFFIRanges::from_vec(ranges));
            }
            0
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_captures(
    regex: *const FerroniFFIRegex,
    text: *const u8,
    text_length: usize,
    options: *const FerroniFFISearchOptions,
    out_groups: *mut FerroniFFIRanges,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(regex) = (unsafe { regex.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "regex handle is null") };
        return -1;
    };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };
    let options_ref = unsafe { options.as_ref() };
    let start = start_from(options_ref);
    if let Err(message) = validate_start(text, start) {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
        return -1;
    }
    let search = search_options_from(options_ref);

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, -1, || {
            match regex.regex.captures_at_with(text, start, search) {
                Ok(Some(captures)) => {
                    let groups = (0..regex.capture_names.len())
                        .map(|index| {
                            captures
                                .get(index)
                                .map_or_else(FerroniFFIRange::none, FerroniFFIRange::from_match)
                        })
                        .collect();
                    if !out_groups.is_null() {
                        // SAFETY: the caller passes a writable pointer.
                        out_groups.write(FerroniFFIRanges::from_vec(groups));
                    }
                    1
                }
                Ok(None) => {
                    if !out_groups.is_null() {
                        // SAFETY: the caller passes a writable pointer.
                        out_groups.write(FerroniFFIRanges::empty());
                    }
                    0
                }
                Err(value) => {
                    // SAFETY: forwarded from the caller's contract.
                    set_regex_error(error, value);
                    -1
                }
            }
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_captures_all(
    regex: *const FerroniFFIRegex,
    text: *const u8,
    text_length: usize,
    options: *const FerroniFFISearchOptions,
    out_groups: *mut FerroniFFIRanges,
    out_match_count: *mut usize,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(regex) = (unsafe { regex.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "regex handle is null") };
        return -1;
    };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };
    let options_ref = unsafe { options.as_ref() };
    let start = start_from(options_ref);
    if let Err(message) = validate_start(text, start) {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
        return -1;
    }
    let search = search_options_from(options_ref);

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, -1, || {
            let mut walker = MatchWalker::new(text, start);
            let mut groups = Vec::new();
            let mut match_count = 0usize;
            loop {
                match walker.next(
                    |position| regex.regex.captures_at_with(text, position, search),
                    captures_bounds,
                ) {
                    Ok(Some(captures)) => {
                        match_count += 1;
                        for index in 0..regex.capture_names.len() {
                            groups.push(
                                captures.get(index).map_or_else(
                                    FerroniFFIRange::none,
                                    FerroniFFIRange::from_match,
                                ),
                            );
                        }
                    }
                    Ok(None) => break,
                    Err(value) => {
                        // SAFETY: forwarded from the caller's contract.
                        set_regex_error(error, value);
                        return -1;
                    }
                }
            }
            if !out_groups.is_null() {
                // SAFETY: the caller passes a writable pointer.
                out_groups.write(FerroniFFIRanges::from_vec(groups));
            }
            if !out_match_count.is_null() {
                // SAFETY: the caller passes a writable pointer.
                out_match_count.write(match_count);
            }
            0
        })
    }
}

// === Replacing and splitting ===

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_replace(
    regex: *const FerroniFFIRegex,
    text: *const u8,
    text_length: usize,
    replacement: *const u8,
    replacement_length: usize,
    limit: usize,
    options: *const FerroniFFISearchOptions,
    out_replaced: *mut bool,
    error: *mut FerroniFFIError,
) -> FerroniFFIString {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(regex) = (unsafe { regex.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "regex handle is null") };
        return FerroniFFIString::empty();
    };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return FerroniFFIString::empty();
        }
    };
    // SAFETY: the caller passes replacement_length readable bytes.
    let replacement = match unsafe { str_from_raw(replacement, replacement_length) } {
        Ok(replacement) => replacement,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return FerroniFFIString::empty();
        }
    };
    let search = search_options_from(unsafe { options.as_ref() });

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, FerroniFFIString::empty(), || {
            let result = if limit == 0 {
                match regex.regex.replace_all_with(text, replacement, search) {
                    Ok(value) => value,
                    Err(value) => {
                        // SAFETY: forwarded from the caller's contract.
                        set_regex_error(error, value);
                        return FerroniFFIString::empty();
                    }
                }
            } else {
                regex.regex.replacen(text, limit, replacement)
            };
            match result {
                // Nothing matched: the caller still owns the original text,
                // so hand back no buffer instead of copying it.
                Cow::Borrowed(_) => {
                    if !out_replaced.is_null() {
                        // SAFETY: the caller passes a writable pointer.
                        out_replaced.write(false);
                    }
                    FerroniFFIString::empty()
                }
                Cow::Owned(value) => {
                    if !out_replaced.is_null() {
                        // SAFETY: the caller passes a writable pointer.
                        out_replaced.write(true);
                    }
                    FerroniFFIString::from_string(value)
                }
            }
        })
    }
}

/// Converts split pieces, which are subslices of `text`, to byte ranges.
fn piece_ranges(text: &str, pieces: &[&str]) -> Vec<FerroniFFIRange> {
    let base = text.as_ptr() as usize;
    pieces
        .iter()
        .map(|piece| {
            let start = piece.as_ptr() as usize - base;
            let end = start + piece.len();
            debug_assert!(end <= text.len());
            FerroniFFIRange::from_bounds(start, end)
        })
        .collect()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_regex_split(
    regex: *const FerroniFFIRegex,
    text: *const u8,
    text_length: usize,
    limit: usize,
    out_pieces: *mut FerroniFFIRanges,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(regex) = (unsafe { regex.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "regex handle is null") };
        return -1;
    };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, -1, || {
            let pieces: Vec<&str> = if limit == 0 {
                regex.regex.split(text).collect()
            } else {
                regex.regex.splitn(text, limit).collect()
            };
            if !out_pieces.is_null() {
                // SAFETY: the caller passes a writable pointer.
                out_pieces.write(FerroniFFIRanges::from_vec(piece_ranges(text, &pieces)));
            }
            0
        })
    }
}

// === Scanner ===

/// Builds a scanner from the C pattern list, with an optional shared cache.
unsafe fn build_scanner(
    patterns: *const u8,
    patterns_length: usize,
    pattern_starts: *const usize,
    pattern_count: usize,
    config: *const FerroniFFIScannerConfig,
    cache: Option<&mut FerroniFFIScannerPatternCache>,
    error: *mut FerroniFFIError,
) -> *mut FerroniFFIScanner {
    // SAFETY: forwarded from the caller's contract.
    let patterns = match unsafe {
        pattern_list_from_raw(patterns, patterns_length, pattern_starts, pattern_count)
    } {
        Ok(patterns) => patterns,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return ptr::null_mut();
        }
    };
    // SAFETY: a non-null pointer comes from the caller and is readable.
    let config = if config.is_null() {
        FerroniFFIScannerConfig::default()
    } else {
        unsafe { *config }
    };
    let (scanner_config, optimize_backtracking) = scanner_config_from(&config);

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, ptr::null_mut(), || {
            let result = match cache {
                Some(cache) => {
                    if optimize_backtracking {
                        Scanner::with_backtracking_optimization_and_pattern_cache(
                            &patterns,
                            &scanner_config,
                            &mut cache.cache,
                        )
                    } else {
                        Scanner::with_pattern_cache(&patterns, &scanner_config, &mut cache.cache)
                    }
                }
                None => {
                    if optimize_backtracking {
                        Scanner::with_backtracking_optimization(&patterns, &scanner_config)
                    } else {
                        Scanner::with_config(&patterns, &scanner_config)
                    }
                }
            };
            match result {
                Ok(scanner) => Box::into_raw(Box::new(FerroniFFIScanner {
                    scanner,
                    utf16_text: None,
                })),
                Err(value) => {
                    // SAFETY: forwarded from the caller's contract.
                    set_regex_error(error, value);
                    ptr::null_mut()
                }
            }
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_new(
    patterns: *const u8,
    patterns_length: usize,
    pattern_starts: *const usize,
    pattern_count: usize,
    config: *const FerroniFFIScannerConfig,
    error: *mut FerroniFFIError,
) -> *mut FerroniFFIScanner {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    // SAFETY: forwarded from the caller's contract.
    unsafe {
        build_scanner(
            patterns,
            patterns_length,
            pattern_starts,
            pattern_count,
            config,
            None,
            error,
        )
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_new_with_pattern_cache(
    patterns: *const u8,
    patterns_length: usize,
    pattern_starts: *const usize,
    pattern_count: usize,
    config: *const FerroniFFIScannerConfig,
    cache: *mut FerroniFFIScannerPatternCache,
    error: *mut FerroniFFIError,
) -> *mut FerroniFFIScanner {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(cache) = (unsafe { cache.as_mut() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe {
            set_error(
                error,
                ERROR_INVALID_ARGUMENT,
                0,
                "pattern cache handle is null",
            )
        };
        return ptr::null_mut();
    };
    // SAFETY: forwarded from the caller's contract.
    unsafe {
        build_scanner(
            patterns,
            patterns_length,
            pattern_starts,
            pattern_count,
            config,
            Some(cache),
            error,
        )
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_free(scanner: *mut FerroniFFIScanner) {
    if scanner.is_null() {
        return;
    }
    // SAFETY: the pointer came from ferroni_ffi_scanner_new and is freed once.
    drop(unsafe { Box::from_raw(scanner) });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_find_next_match(
    scanner: *mut FerroniFFIScanner,
    text: *const u8,
    text_length: usize,
    start_position: usize,
    options: u32,
    utf16: bool,
    out_index: *mut usize,
    out_captures: *mut FerroniFFICaptures,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };
    let find_options = ScannerFindOptions::from_bits(options);
    // SAFETY: forwarded from the caller's contract.
    unsafe {
        scanner_search(scanner, error, out_index, out_captures, |scanner| {
            if utf16 {
                with_utf16_string(scanner, text, |scanner, string| {
                    scanner.find_next_match_utf16(string, start_position, find_options)
                })
            } else {
                scanner
                    .scanner
                    .find_next_match(text, start_position, find_options)
            }
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_find_next_match_with_id(
    scanner: *mut FerroniFFIScanner,
    text: *const u8,
    text_length: usize,
    str_id: u64,
    start_position: usize,
    options: u32,
    utf16: bool,
    out_index: *mut usize,
    out_captures: *mut FerroniFFICaptures,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    // SAFETY: the caller passes text_length readable bytes.
    let text = match unsafe { str_from_raw(text, text_length) } {
        Ok(text) => text,
        Err(message) => {
            // SAFETY: forwarded from the caller's contract.
            unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, message) };
            return -1;
        }
    };
    let find_options = ScannerFindOptions::from_bits(options);
    // SAFETY: forwarded from the caller's contract.
    unsafe {
        scanner_search(scanner, error, out_index, out_captures, |scanner| {
            if utf16 {
                with_utf16_string(scanner, text, |scanner, string| {
                    scanner.find_next_match_utf16_with_id(
                        string,
                        str_id,
                        start_position,
                        find_options,
                    )
                })
            } else {
                scanner
                    .scanner
                    .find_next_match_with_id(text, str_id, start_position, find_options)
            }
        })
    }
}

// === Scanner pattern cache ===

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_new()
-> *mut FerroniFFIScannerPatternCache {
    Box::into_raw(Box::new(FerroniFFIScannerPatternCache {
        cache: ScannerPatternCache::new(),
    }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_free(
    cache: *mut FerroniFFIScannerPatternCache,
) {
    if cache.is_null() {
        return;
    }
    // SAFETY: the pointer came from ferroni_ffi_scanner_pattern_cache_new and
    // is freed once.
    drop(unsafe { Box::from_raw(cache) });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_len(
    cache: *const FerroniFFIScannerPatternCache,
) -> usize {
    // SAFETY: the caller promises a live handle.
    unsafe { cache.as_ref() }.map_or(0, |cache| cache.cache.len())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_is_empty(
    cache: *const FerroniFFIScannerPatternCache,
) -> bool {
    // SAFETY: the caller promises a live handle.
    unsafe { cache.as_ref() }.is_none_or(|cache| cache.cache.is_empty())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_clear(
    cache: *mut FerroniFFIScannerPatternCache,
) {
    if let Some(cache) = unsafe { cache.as_mut() } {
        cache.cache.clear();
    }
}

// === Precompiled scanner programs ===

/// Opens a precompiled archive. Only its header and index are checked here;
/// programs decode lazily when a scanner misses its pattern cache.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_precompiled_patterns_from_bytes(
    data: *const u8,
    length: usize,
    error: *mut FerroniFFIError,
) -> *mut FerroniFFIPrecompiledPatterns {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let bytes = if length == 0 {
        Vec::new()
    } else if data.is_null() {
        // SAFETY: forwarded from the caller's contract.
        unsafe { set_error(error, ERROR_INVALID_ARGUMENT, 0, "archive pointer is null") };
        return ptr::null_mut();
    } else {
        // SAFETY: the caller passes length readable bytes.
        unsafe { slice::from_raw_parts(data, length) }.to_vec()
    };

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(
            error,
            ptr::null_mut(),
            || match PrecompiledPatterns::from_bytes(bytes) {
                Ok(patterns) => Box::into_raw(Box::new(FerroniFFIPrecompiledPatterns { patterns })),
                Err(value) => {
                    set_precompiled_error(error, value);
                    ptr::null_mut()
                }
            },
        )
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_precompiled_patterns_free(
    patterns: *mut FerroniFFIPrecompiledPatterns,
) {
    if patterns.is_null() {
        return;
    }
    // SAFETY: the pointer came from ferroni_ffi_precompiled_patterns_from_bytes
    // and is freed once.
    drop(unsafe { Box::from_raw(patterns) });
}

/// Number of indexed programs, including ones not decoded yet.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_precompiled_patterns_len(
    patterns: *const FerroniFFIPrecompiledPatterns,
) -> usize {
    // SAFETY: the caller promises a live handle.
    unsafe { patterns.as_ref() }.map_or(0, |patterns| patterns.patterns.len())
}

/// Whether the archive indexes no programs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_precompiled_patterns_is_empty(
    patterns: *const FerroniFFIPrecompiledPatterns,
) -> bool {
    // SAFETY: the caller promises a live handle.
    unsafe { patterns.as_ref() }.is_none_or(|patterns| patterns.patterns.is_empty())
}

/// Attaches an archive to consult on cache misses. The archive is shared, not
/// consumed, so the caller keeps ownership of `patterns`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_add_precompiled(
    cache: *mut FerroniFFIScannerPatternCache,
    patterns: *const FerroniFFIPrecompiledPatterns,
) -> bool {
    let Some(cache) = (unsafe { cache.as_mut() }) else {
        return false;
    };
    let Some(patterns) = (unsafe { patterns.as_ref() }) else {
        return false;
    };
    cache.cache.add_precompiled(patterns.patterns.clone());
    true
}

/// Removes attached archives. Decoded programs and existing scanners stay.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_clear_precompiled(
    cache: *mut FerroniFFIScannerPatternCache,
) {
    if let Some(cache) = unsafe { cache.as_mut() } {
        cache.cache.clear_precompiled();
    }
}

/// Exports the cache's decoded programs. Returns 0 on success and -1 on error;
/// the archive bytes are written to `out_bytes` and must be freed with
/// ferroni_ffi_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ferroni_ffi_scanner_pattern_cache_export_precompiled(
    cache: *const FerroniFFIScannerPatternCache,
    out_bytes: *mut FerroniFFIString,
    error: *mut FerroniFFIError,
) -> i32 {
    // SAFETY: forwarded from the caller's contract.
    unsafe { clear_error(error) };
    let Some(cache) = (unsafe { cache.as_ref() }) else {
        // SAFETY: forwarded from the caller's contract.
        unsafe {
            set_error(
                error,
                ERROR_INVALID_ARGUMENT,
                0,
                "pattern cache handle is null",
            )
        };
        return -1;
    };

    // SAFETY: forwarded from the caller's contract.
    unsafe {
        guard(error, -1, || match cache.cache.export_precompiled() {
            Ok(bytes) => {
                if !out_bytes.is_null() {
                    // SAFETY: the caller passes a writable pointer.
                    out_bytes.write(FerroniFFIString::from_bytes(bytes));
                }
                0
            }
            Err(value) => {
                set_precompiled_error(error, value);
                -1
            }
        })
    }
}
