/*
 * ferroni_ffi.h - C ABI for the ferroni regex engine.
 *
 * This header is the boundary between the Rust implementation and the Swift
 * wrapper in swift-ferroni. Offsets are UTF-8 byte offsets, exactly as
 * ferroni reports them in Rust, unless a function documents UTF-16 code units
 * (the scanner's utf16 searches).
 *
 * Ownership rules:
 *   - FerroniFFIRegex, FerroniFFIRanges, FerroniFFIScanner,
 *     FerroniFFIScannerPatternCache, FerroniFFICaptures and every
 *     FerroniFFIString returned by ferroni_ffi_regex_replace are owned by the
 *     caller and must be released with the matching *_free function.
 *   - The capture-name bytes written by ferroni_ffi_regex_capture_name are
 *     borrowed from the handle and stay valid until ferroni_ffi_regex_free.
 *   - Out parameters are written only on success (or on error for the error
 *     struct). The caller initializes the error struct to zero.
 */

#ifndef FERRONI_FFI_H
#define FERRONI_FFI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opaque compiled pattern. */
typedef struct FerroniFFIRegex FerroniFFIRegex;

/* Owned UTF-8 buffer. An empty string has data == NULL and length == 0.
 * ferroni_ffi_scanner_pattern_cache_export_precompiled also returns an
 * arbitrary byte archive through this type; release it the same way. */
typedef struct FerroniFFIString {
    uint8_t *data;
    size_t length;
    size_t capacity;
} FerroniFFIString;

/* A match or capture group. `matched` is false for a group that did not
 * participate in the match; start and end are then 0. */
typedef struct FerroniFFIRange {
    size_t start;
    size_t end;
    bool matched;
} FerroniFFIRange;

/* Owned array of ranges. */
typedef struct FerroniFFIRanges {
    FerroniFFIRange *data;
    size_t length;
    size_t capacity;
} FerroniFFIRanges;

/* Opaque handles for the multi-pattern scanner and the compiled-pattern
 * cache scanners share. */
typedef struct FerroniFFIScanner FerroniFFIScanner;
typedef struct FerroniFFIScannerPatternCache FerroniFFIScannerPatternCache;

/* Opaque indexed archive of scanner programs. */
typedef struct FerroniFFIPrecompiledPatterns FerroniFFIPrecompiledPatterns;

/* One capture group of a scanner match. Offsets are UTF-8 byte offsets for
 * the plain searches and UTF-16 code unit offsets for the utf16 ones.
 * Index 0 is the whole match. An unmatched group is reported as
 * start == end == length == 0, as ferroni does. */
typedef struct FerroniFFICaptureIndex {
    size_t start;
    size_t end;
    size_t length;
} FerroniFFICaptureIndex;

/* Owned array of capture groups. */
typedef struct FerroniFFICaptures {
    FerroniFFICaptureIndex *data;
    size_t length;
    size_t capacity;
} FerroniFFICaptures;

/* Values of FerroniFFIError.kind. */
enum {
    FERRONI_FFI_ERROR_NONE = 0,
    FERRONI_FFI_ERROR_SYNTAX = 1,
    FERRONI_FFI_ERROR_TIME_LIMIT = 2,
    FERRONI_FFI_ERROR_RETRY_LIMIT = 3,
    FERRONI_FFI_ERROR_MATCH_STACK_LIMIT = 4,
    FERRONI_FFI_ERROR_MEMORY = 5,
    FERRONI_FFI_ERROR_INVALID_ARGUMENT = 6,
    FERRONI_FFI_ERROR_INTERNAL = 7,
    FERRONI_FFI_ERROR_OTHER = 8,
    FERRONI_FFI_ERROR_PANIC = 9,
    FERRONI_FFI_ERROR_PRECOMPILED = 10
};

/* kind == 0 means no error. code is the original Oniguruma error code. */
typedef struct FerroniFFIError {
    uint32_t kind;
    int32_t code;
    FerroniFFIString message;
} FerroniFFIError;

/* Values of FerroniFFICompileOptions.syntax. */
enum {
    FERRONI_FFI_SYNTAX_ONIGURUMA = 0,
    FERRONI_FFI_SYNTAX_ASIS = 1,
    FERRONI_FFI_SYNTAX_POSIX_BASIC = 2,
    FERRONI_FFI_SYNTAX_POSIX_EXTENDED = 3,
    FERRONI_FFI_SYNTAX_EMACS = 4,
    FERRONI_FFI_SYNTAX_GREP = 5,
    FERRONI_FFI_SYNTAX_GNU_REGEX = 6,
    FERRONI_FFI_SYNTAX_JAVA = 7,
    FERRONI_FFI_SYNTAX_PERL = 8,
    FERRONI_FFI_SYNTAX_PERL_NG = 9,
    FERRONI_FFI_SYNTAX_RUBY = 10,
    FERRONI_FFI_SYNTAX_PYTHON = 11
};

/* multi_line_anchors: -1 keeps the syntax default, 0 disables, 1 enables. */
typedef struct FerroniFFICompileOptions {
    bool case_insensitive;
    bool dot_matches_newline;
    int32_t multi_line_anchors;
    bool extended;
    bool capture_group;
    bool optimize_backtracking;
    bool reject_backtracking_risks;
    uint32_t syntax;
} FerroniFFICompileOptions;

/* start is a UTF-8 byte offset and must be a character boundary.
 * A has_* flag of false keeps the process-wide limit; true applies the value
 * (where 0 removes that limit, as in Oniguruma). */
typedef struct FerroniFFISearchOptions {
    size_t start;
    uint64_t timeout_millis;
    bool has_timeout;
    uint64_t retry_limit_in_match;
    bool has_retry_limit_in_match;
    uint64_t retry_limit_in_search;
    bool has_retry_limit_in_search;
    uint32_t match_stack_limit;
    bool has_match_stack_limit;
} FerroniFFISearchOptions;

/* Options for compiling a scanner's pattern set. multi_line_anchors works as
 * in FerroniFFICompileOptions. captures_unnamed_groups defaults to true, as in
 * vscode-oniguruma. prefilter selects the multi-pattern DFA pre-filter (true
 * is ferroni's Auto mode, false is Off); prefilter_warmup is the number of
 * searches answered before it is built. */
typedef struct FerroniFFIScannerConfig {
    bool case_insensitive;
    bool dot_matches_newline;
    int32_t multi_line_anchors;
    bool extended;
    bool captures_unnamed_groups;
    bool optimize_backtracking;
    uint32_t syntax;
    bool prefilter;
    uint32_t prefilter_warmup;
} FerroniFFIScannerConfig;

/* Memory management. */
void ferroni_ffi_string_free(FerroniFFIString string);
void ferroni_ffi_ranges_free(FerroniFFIRanges *ranges);
void ferroni_ffi_captures_free(FerroniFFICaptures *captures);
void ferroni_ffi_error_free(FerroniFFIError *error);

/* Compiles a UTF-8 pattern. options may be NULL for the defaults.
 * Returns NULL on failure and fills error. */
FerroniFFIRegex *ferroni_ffi_regex_new(const uint8_t *pattern,
                                      size_t pattern_length,
                                      const FerroniFFICompileOptions *options,
                                      FerroniFFIError *error);

void ferroni_ffi_regex_free(FerroniFFIRegex *regex);

/* Number of groups including group 0 (the whole match). */
size_t ferroni_ffi_regex_capture_count(const FerroniFFIRegex *regex);

/* Writes a borrowed view of the name of `index` and returns true when the
 * group is named. The bytes are owned by the regex and stay valid until
 * ferroni_ffi_regex_free; out_name is NULL and out_name_length is 0 when the
 * group is unnamed. Either out parameter may be NULL. */
bool ferroni_ffi_regex_capture_name(const FerroniFFIRegex *regex,
                                   size_t index,
                                   const uint8_t **out_name,
                                   size_t *out_name_length);

/* Return value of the search functions: 1 = match, 0 = no match, -1 = error. */
int32_t ferroni_ffi_regex_is_match(const FerroniFFIRegex *regex,
                                  const uint8_t *text,
                                  size_t text_length,
                                  const FerroniFFISearchOptions *options,
                                  FerroniFFIError *error);

int32_t ferroni_ffi_regex_find(const FerroniFFIRegex *regex,
                              const uint8_t *text,
                              size_t text_length,
                              const FerroniFFISearchOptions *options,
                              FerroniFFIRange *out_match,
                              FerroniFFIError *error);

/* 0 = success (out_ranges may hold zero entries), -1 = error. */
int32_t ferroni_ffi_regex_find_all(const FerroniFFIRegex *regex,
                                  const uint8_t *text,
                                  size_t text_length,
                                  const FerroniFFISearchOptions *options,
                                  FerroniFFIRanges *out_ranges,
                                  FerroniFFIError *error);

int32_t ferroni_ffi_regex_captures(const FerroniFFIRegex *regex,
                                  const uint8_t *text,
                                  size_t text_length,
                                  const FerroniFFISearchOptions *options,
                                  FerroniFFIRanges *out_groups,
                                  FerroniFFIError *error);

/* Writes capture_count ranges per match, flattened, and the match count.
 * 0 = success, -1 = error. */
int32_t ferroni_ffi_regex_captures_all(const FerroniFFIRegex *regex,
                                      const uint8_t *text,
                                      size_t text_length,
                                      const FerroniFFISearchOptions *options,
                                      FerroniFFIRanges *out_groups,
                                      size_t *out_match_count,
                                      FerroniFFIError *error);

/* Replaces matches with a template ($1, $name). limit == 0 replaces every
 * match; otherwise at most `limit` matches. Search options apply to every
 * search when limit == 0.
 *
 * out_replaced is false when nothing matched: the input text is unchanged and
 * an empty string is returned. When out_replaced is true the returned string
 * is the new text and must be freed with ferroni_ffi_string_free. Returns an
 * empty string on error. */
FerroniFFIString ferroni_ffi_regex_replace(const FerroniFFIRegex *regex,
                                           const uint8_t *text,
                                           size_t text_length,
                                           const uint8_t *replacement,
                                           size_t replacement_length,
                                           size_t limit,
                                           const FerroniFFISearchOptions *options,
                                           bool *out_replaced,
                                           FerroniFFIError *error);

/* Splits text at every match. limit == 0 returns every piece; otherwise at
 * most `limit` pieces (like Rust's splitn). The pieces are written as byte
 * ranges into the input text, so no text is copied. 0 = success, -1 = error. */
int32_t ferroni_ffi_regex_split(const FerroniFFIRegex *regex,
                               const uint8_t *text,
                               size_t text_length,
                               size_t limit,
                               FerroniFFIRanges *out_pieces,
                               FerroniFFIError *error);

/* === Scanner ===
 *
 * A scanner compiles a set of patterns once and returns the earliest match,
 * breaking ties by pattern order, as vscode-oniguruma's OnigScanner does.
 *
 * The pattern list is passed as one UTF-8 blob: `patterns` holds every
 * pattern's bytes concatenated, and `pattern_starts` holds pattern_count + 1
 * offsets into it (pattern i is patterns[pattern_starts[i]..pattern_starts[i+1]]).
 * config may be NULL for the defaults.
 */

/* Returns NULL on failure and fills error. */
FerroniFFIScanner *ferroni_ffi_scanner_new(const uint8_t *patterns,
                                           size_t patterns_length,
                                           const size_t *pattern_starts,
                                           size_t pattern_count,
                                           const FerroniFFIScannerConfig *config,
                                           FerroniFFIError *error);

/* Like ferroni_ffi_scanner_new, sharing compiled patterns through cache.
 * The cache is modified and must not be used concurrently. */
FerroniFFIScanner *ferroni_ffi_scanner_new_with_pattern_cache(
    const uint8_t *patterns,
    size_t patterns_length,
    const size_t *pattern_starts,
    size_t pattern_count,
    const FerroniFFIScannerConfig *config,
    FerroniFFIScannerPatternCache *cache,
    FerroniFFIError *error);

void ferroni_ffi_scanner_free(FerroniFFIScanner *scanner);

/* Finds the next match.
 *
 * start_position is a UTF-8 byte offset when utf16 is false and a UTF-16 code
 * unit offset when it is true. With utf16 the text is wrapped in ferroni's
 * OnigString inside this library and the capture offsets are converted to
 * UTF-16 code units as well.
 *
 * options is a bitmask: 1 = the start of the text is not the start of the
 * string (\A), 2 = the end is not the end (\z, \Z), 4 = the start position is
 * not the start of the search (\G).
 *
 * Returns 1 = match, 0 = no match, -1 = error. On a match out_index and
 * out_captures are written. out_captures may hold the allocation of an
 * earlier search: it is then reused instead of allocating again, so callers
 * keep one buffer across searches and release it once with
 * ferroni_ffi_captures_free. On no match (or error) out_captures is left
 * untouched. out_index and out_captures may be NULL. */
int32_t ferroni_ffi_scanner_find_next_match(FerroniFFIScanner *scanner,
                                           const uint8_t *text,
                                           size_t text_length,
                                           size_t start_position,
                                           uint32_t options,
                                           bool utf16,
                                           size_t *out_index,
                                           FerroniFFICaptures *out_captures,
                                           FerroniFFIError *error);

/* Like ferroni_ffi_scanner_find_next_match, reusing the scanner's per-regex
 * cache when the same str_id is passed while advancing through one text. */
int32_t ferroni_ffi_scanner_find_next_match_with_id(FerroniFFIScanner *scanner,
                                                    const uint8_t *text,
                                                    size_t text_length,
                                                    uint64_t str_id,
                                                    size_t start_position,
                                                    uint32_t options,
                                                    bool utf16,
                                                    size_t *out_index,
                                                    FerroniFFICaptures *out_captures,
                                                    FerroniFFIError *error);

/* === Scanner pattern cache === */

FerroniFFIScannerPatternCache *ferroni_ffi_scanner_pattern_cache_new(void);

void ferroni_ffi_scanner_pattern_cache_free(FerroniFFIScannerPatternCache *cache);

/* Number of compiled patterns the cache holds. */
size_t ferroni_ffi_scanner_pattern_cache_len(const FerroniFFIScannerPatternCache *cache);

bool ferroni_ffi_scanner_pattern_cache_is_empty(
    const FerroniFFIScannerPatternCache *cache);

/* Drops the cache's references. Scanners already built keep theirs. */
void ferroni_ffi_scanner_pattern_cache_clear(FerroniFFIScannerPatternCache *cache);

/* === Precompiled scanner programs ===
 *
 * A pattern cache can export its compiled scanner programs as one indexed,
 * versioned archive. Another process opens the archive and attaches it to its
 * own cache: patterns found there are decoded lazily instead of compiled, and
 * absent, incompatible or corrupt entries fall back to the compiler.
 * Keep the original patterns and compatible compile settings.
 */

/* Opens an archive. Returns NULL on failure and fills error. Only the header
 * and index are checked; individual programs are validated when decoded. */
FerroniFFIPrecompiledPatterns *ferroni_ffi_precompiled_patterns_from_bytes(
    const uint8_t *data,
    size_t length,
    FerroniFFIError *error);

void ferroni_ffi_precompiled_patterns_free(FerroniFFIPrecompiledPatterns *patterns);

/* Number of indexed programs, including ones not decoded yet. */
size_t ferroni_ffi_precompiled_patterns_len(const FerroniFFIPrecompiledPatterns *patterns);

bool ferroni_ffi_precompiled_patterns_is_empty(
    const FerroniFFIPrecompiledPatterns *patterns);

/* Attaches an archive to consult on cache misses and returns true.
 * The archive is shared, not consumed: the caller keeps ownership of
 * `patterns` and must still free it. Returns false for a NULL handle. */
bool ferroni_ffi_scanner_pattern_cache_add_precompiled(
    FerroniFFIScannerPatternCache *cache,
    const FerroniFFIPrecompiledPatterns *patterns);

/* Removes attached archives. Decoded programs and existing scanners stay. */
void ferroni_ffi_scanner_pattern_cache_clear_precompiled(
    FerroniFFIScannerPatternCache *cache);

/* Exports the cache's decoded programs in deterministic order. Returns 0 on
 * success and -1 on error. On success out_bytes holds the archive and must be
 * freed with ferroni_ffi_string_free. */
int32_t ferroni_ffi_scanner_pattern_cache_export_precompiled(
    const FerroniFFIScannerPatternCache *cache,
    FerroniFFIString *out_bytes,
    FerroniFFIError *error);

#ifdef __cplusplus
} /* extern "C" */
#endif

#endif /* FERRONI_FFI_H */
