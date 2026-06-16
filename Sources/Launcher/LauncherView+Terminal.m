// LauncherView+Terminal.m — the Terminal History tool pane: parse + dedup
// shell history across zsh / bash / fish, then render copy-on-click rows.
#import "LauncherView_Internal.h"
#import "Foundation.h"

@implementation LauncherView (Terminal)

// Deduplicated shell-history commands across zsh / bash / fish, newest
// first. Cached for the lifetime of the launcher view.
- (NSArray<MPTerminalCommand *> *)_terminalHistory {
    if (_terminalCommands) return _terminalCommands;
    NSString *home = NSHomeDirectory();

    // (file, shell, fish-format?) — fish stores "- cmd: <command>" entries.
    NSArray<NSArray *> *files = @[
        @[[home stringByAppendingPathComponent:@".zsh_history"],  @"zsh",  @NO],
        @[[home stringByAppendingPathComponent:@".bash_history"], @"bash", @NO],
        @[[home stringByAppendingPathComponent:@".local/share/fish/fish_history"], @"fish", @YES],
    ];

    // command → MPTerminalCommand (dedup). We track each command's freshest
    // occurrence: a parsed timestamp when available (zsh epoch / fish when:),
    // otherwise a monotonically increasing sequence so later lines in the
    // file (= more recent) win ties.
    NSMutableDictionary<NSString *, MPTerminalCommand *> *map = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *seqByCmd = [NSMutableDictionary dictionary];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSInteger seq = 0;

    // Plain histories carry no per-command time, so the global `seq` (read
    // order) is the only recency signal. Reading the files in a fixed order
    // would make an *old* file that happens to be read last (e.g. a 2-year-old
    // .bash_history) outrank every fresh zsh command. Visit the files oldest
    // → newest by modification time so the freshest file's commands get the
    // largest `seq`, matching `history`'s reverse-chronological order across
    // shells. (Within one file, line order is preserved, exactly like
    // `history`'s numbering.)
    files = [files sortedArrayUsingComparator:^NSComparisonResult(NSArray *x, NSArray *y) {
        NSDate *mx = [fm attributesOfItemAtPath:x[0] error:NULL].fileModificationDate;
        NSDate *my = [fm attributesOfItemAtPath:y[0] error:NULL].fileModificationDate;
        if (!mx && !my) return NSOrderedSame;
        if (!mx) return NSOrderedAscending;   // missing/unreadable → treat as oldest
        if (!my) return NSOrderedDescending;
        return [mx compare:my];               // oldest first → smallest seq
    }];

    for (NSArray *entry in files) {
        NSString *path = entry[0];
        NSString *shell = entry[1];
        BOOL fishFmt = [entry[2] boolValue];
        if (![fm fileExistsAtPath:path]) continue;

        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) continue;
        // zsh "metafies" every byte >= 0x80 in its history file (Meta byte
        // 0x83 followed by origByte ^ 0x20), so reading the raw bytes as
        // UTF-8 fails on any Cyrillic / emoji / box-drawing character. Undo
        // that first (zsh only — fish/bash write plain UTF-8), then decode
        // leniently so a single stray byte can't blank out the whole file or
        // mangle every non-ASCII command into Latin-1 garbage.
        NSData *decoded = fishFmt ? data : [self _unmetafyZshHistory:data];
        NSString *raw = [self _lenientUTF8StringFromData:decoded];
        if (!raw) continue;

        // Only zsh-extended (": <epoch>:0;cmd") and fish ("when:") carry a
        // real per-command timestamp. Plain histories (default zsh / bash)
        // store no time at all, and the file's mtime only reflects the last
        // *flush* (zsh writes on shell exit, not per command) — so any
        // interpolation against it produces misleading "N hours ago" values
        // for commands that ran seconds ago. We therefore leave lastRun nil
        // for plain histories and order them purely by file sequence
        // (later line = more recent); the time column stays empty rather
        // than lying.
        NSArray<NSString *> *physical = [raw componentsSeparatedByString:@"\n"];
        // zsh/bash store a multi-line command as several physical lines where
        // every line but the last ends in an (odd) trailing backslash. Stitch
        // those back into one logical entry (keeping the real newlines) before
        // we treat each entry as a single command. fish keeps its own YAML
        // structure, so it is parsed line-by-line below.
        NSArray<NSString *> *lines = fishFmt ? physical
                                             : [self _coalesceContinuationLines:physical];

        // fish stores the timestamp on a separate "  when: <epoch>" line that
        // follows each "- cmd:" line. Track the most recently parsed command
        // so we can attach the when: epoch to it.
        MPTerminalCommand *fishPending = nil;

        for (NSString *line in lines) {
            // fish "when:" — attach to the command we just parsed.
            if (fishFmt) {
                NSString *t = [line stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
                if ([t hasPrefix:@"when:"]) {
                    double epoch = [[t substringFromIndex:5] doubleValue];
                    if (fishPending && epoch > 0) {
                        NSDate *d = [NSDate dateWithTimeIntervalSince1970:epoch];
                        if (!fishPending.lastRun ||
                            [d compare:fishPending.lastRun] == NSOrderedDescending) {
                            fishPending.lastRun = d;
                        }
                    }
                    continue;
                }
            }

            NSDate *ts = nil;
            NSString *cmd = [self _parseHistoryLine:line fish:fishFmt timestamp:&ts];
            if (cmd.length == 0) { continue; }

            seq++;
            MPTerminalCommand *existing = map[cmd];
            if (existing) {
                existing.count += 1;
                if (ts && (!existing.lastRun ||
                           [ts compare:existing.lastRun] == NSOrderedDescending)) {
                    existing.lastRun = ts;
                }
                // Files are visited oldest → newest and each file top → bottom,
                // so every later occurrence is fresher than the stored one.
                // Adopt its shell (and bump the sequence) so a command shows
                // the shell it was *most recently* run in, not the first one we
                // happened to read it from. (Fixes a command run last in zsh
                // still being labelled "bash" because the stale bash copy was
                // read first.)
                existing.shell = shell;
                seqByCmd[cmd] = @(seq);
                fishPending = existing;
            } else {
                MPTerminalCommand *c = [MPTerminalCommand new];
                c.command = cmd;
                c.count = 1;
                c.shell = shell;
                c.lastRun = ts;
                map[cmd] = c;
                seqByCmd[cmd] = @(seq);
                fishPending = c;
            }
        }
    }

    NSArray<MPTerminalCommand *> *all = map.allValues;
    // Sort by recency: prefer parsed timestamps; fall back to file sequence
    // (later line = more recent). This makes the time column meaningful and
    // surfaces the freshest commands first.
    _terminalCommands = [all sortedArrayUsingComparator:^NSComparisonResult(MPTerminalCommand *a, MPTerminalCommand *b) {
        if (a.lastRun && b.lastRun) {
            return [b.lastRun compare:a.lastRun];  // newest first
        }
        if (a.lastRun && !b.lastRun) return NSOrderedAscending;
        if (!a.lastRun && b.lastRun) return NSOrderedDescending;
        NSInteger sa = seqByCmd[a.command].integerValue;
        NSInteger sb = seqByCmd[b.command].integerValue;
        if (sa != sb) return (sa > sb) ? NSOrderedAscending : NSOrderedDescending;
        return [a.command localizedCaseInsensitiveCompare:b.command];
    }];
    return _terminalCommands;
}

// Reverse zsh history "metafication": zsh stores any byte >= 0x80 as the
// Meta marker 0x83 followed by (origByte ^ 0x20). Restoring the original
// bytes turns the file back into the valid UTF-8 the user actually typed
// (Cyrillic, emoji, em-dashes, …). Bytes that aren't part of a meta pair
// are passed through untouched.
- (NSData *)_unmetafyZshHistory:(NSData *)data {
    const unsigned char *bytes = data.bytes;
    NSUInteger len = data.length;
    NSMutableData *out = [NSMutableData dataWithCapacity:len];
    for (NSUInteger i = 0; i < len; i++) {
        unsigned char b = bytes[i];
        if (b == 0x83 && i + 1 < len) {
            unsigned char orig = bytes[++i] ^ 0x20;
            [out appendBytes:&orig length:1];
        } else {
            [out appendBytes:&b length:1];
        }
    }
    return out;
}

// Decode bytes as UTF-8, but never return nil for an otherwise-valid file
// that contains a few stray non-UTF-8 bytes. We first try strict UTF-8;
// failing that we let NSString do a lossy decode (replacing bad bytes with
// U+FFFD) so the rest of the history — including all valid Cyrillic — still
// shows up instead of falling back to Latin-1 mojibake.
- (NSString *)_lenientUTF8StringFromData:(NSData *)data {
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (s) return s;
    // Foundation's UTF-8 decoder is all-or-nothing, so build a sanitized copy
    // that drops only the invalid bytes and keeps every valid (multi-byte)
    // sequence — preserving Cyrillic/emoji instead of collapsing to Latin-1.
    const unsigned char *b = data.bytes;
    NSUInteger len = data.length;
    NSMutableData *clean = [NSMutableData dataWithCapacity:len];
    NSUInteger i = 0;
    while (i < len) {
        unsigned char c = b[i];
        NSUInteger seq = 0;
        if (c < 0x80)                         seq = 1;          // ASCII
        else if ((c & 0xE0) == 0xC0)          seq = 2;          // 110xxxxx
        else if ((c & 0xF0) == 0xE0)          seq = 3;          // 1110xxxx
        else if ((c & 0xF8) == 0xF0)          seq = 4;          // 11110xxx
        if (seq == 0 || i + seq > len) { i++; continue; }       // bad lead byte
        BOOL ok = YES;
        for (NSUInteger k = 1; k < seq; k++) {
            if ((b[i + k] & 0xC0) != 0x80) { ok = NO; break; }  // bad continuation
        }
        if (ok) { [clean appendBytes:b + i length:seq]; i += seq; }
        else    { i++; }
    }
    NSString *lossy = [[NSString alloc] initWithData:clean encoding:NSUTF8StringEncoding];
    if (lossy) return lossy;
    // Last resort: keep historical behaviour rather than dropping the file.
    return [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
}

// Join physical history lines that belong to one multi-line command back
// into a single logical entry. zsh/bash escape interior newlines with a
// trailing backslash, so a line continues onto the next iff it ends in an
// *odd* number of backslashes (an even count is a literal escaped backslash,
// not a continuation). Re-inserting the "\n" preserves the command's shape so
// it copies back verbatim.
- (NSArray<NSString *> *)_coalesceContinuationLines:(NSArray<NSString *> *)physical {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableString *pending = nil;
    for (NSString *line in physical) {
        NSUInteger trailing = 0;
        NSInteger i = (NSInteger)line.length - 1;
        while (i >= 0 && [line characterAtIndex:(NSUInteger)i] == '\\') { trailing++; i--; }
        BOOL continues = (trailing % 2) == 1;

        if (pending) {
            [pending appendString:@"\n"];
        } else {
            pending = [NSMutableString string];
        }

        if (continues) {
            // Drop the single trailing backslash that marks the continuation,
            // keep any escaped backslashes that precede it.
            [pending appendString:[line substringToIndex:line.length - 1]];
        } else {
            [pending appendString:line];
            [out addObject:[pending copy]];
            pending = nil;
        }
    }
    if (pending) [out addObject:[pending copy]];
    return out;
}

// Single-pass unescape of a fish history cmd value: "\n" → newline,
// "\\" → backslash. Any other "\x" sequence is left as the literal x.
- (NSString *)_fishUnescape:(NSString *)s {
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length];
    NSUInteger n = s.length;
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '\\' && i + 1 < n) {
            unichar next = [s characterAtIndex:++i];
            if (next == 'n')       [out appendString:@"\n"];
            else if (next == '\\') [out appendString:@"\\"];
            else [out appendFormat:@"%C", next];
        } else {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

// Extract the command text (and optional timestamp) from one raw history
// line. Handles:
//   • zsh extended history:  ": 1700000000:0;git status"  → "git status" + date
//   • bash/plain:            "git status"                 → "git status"
//   • fish yaml-ish:         "- cmd: git status"          → "git status"
- (NSString *)_parseHistoryLine:(NSString *)line
                           fish:(BOOL)fish
                      timestamp:(NSDate **)outTs {
    if (outTs) *outTs = nil;
    NSString *s = line;
    if (fish) {
        NSString *t = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![t hasPrefix:@"- cmd:"]) return @"";
        s = [[t substringFromIndex:6] stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
        // fish escapes interior newlines/backslashes in the YAML cmd value:
        // "\\n" → newline, "\\\\" → backslash. Single-pass unescape so an
        // escaped backslash isn't mistaken for a newline escape.
        s = [self _fishUnescape:s];
    } else if ([s hasPrefix:@": "]) {
        // zsh extended: ": <epoch>:<dur>;<command>"
        NSRange semi = [s rangeOfString:@";"];
        if (semi.location != NSNotFound) {
            NSString *meta = [s substringWithRange:NSMakeRange(2, semi.location - 2)];
            NSArray<NSString *> *parts = [meta componentsSeparatedByString:@":"];
            if (outTs && parts.count >= 1) {
                double epoch = [parts[0] doubleValue];
                if (epoch > 0) *outTs = [NSDate dateWithTimeIntervalSince1970:epoch];
            }
            s = [s substringFromIndex:semi.location + 1];
        }
    }
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return s;
}

- (void)_rebuildTerminalRows {
    MPStackViewRemoveAllArrangedSubviews(_terminalStack);
    [_terminalRows removeAllObjects];

    NSArray<MPTerminalCommand *> *cmds = MPFilterArrayBySearchQuery(
        [self _terminalHistory], _searchQuery, ^NSString *(MPTerminalCommand *cmd) {
            return cmd.command;
        });
    if (cmds.count == 0) {
        MPAddLauncherPaneEmptyHint(_terminalStack, @"terminal",
            @"No shell history found.\n\n"
            "Plint reads ~/.zsh_history, ~/.bash_history and the fish "
            "history file. Run a few commands in your terminal and reopen "
            "the launcher.",
            YES);
        return;
    }

    __weak typeof(self) weakSelf = self;
    for (MPTerminalCommand *cmd in cmds) {
        MPTerminalRow *row = [[MPTerminalRow alloc] initWithCommand:cmd];
        MPTerminalCommand *captured = cmd;
        __weak MPTerminalRow *weakRow = row;
        row.onActivate = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            MPTerminalRow *strongRow = weakRow;
            if (!self2 || !strongRow) return;
            [self2 _copyTerminalCommand:captured.command fromRow:strongRow];
        };
        [_terminalStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_terminalStack.widthAnchor].active = YES;
        [_terminalRows addObject:row];
    }
}

- (void)_copyTerminalCommand:(NSString *)command fromRow:(MPTerminalRow *)row {
    if (command.length == 0) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:command forType:NSPasteboardTypeString];
    [row flashCopied];
}

@end
