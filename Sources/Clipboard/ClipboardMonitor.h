// ClipboardMonitor.h — in-RAM clipboard history.
//
// Polls NSPasteboard.general.changeCount on a 0.5s timer and snapshots
// each new entry. Text and images only — file refs, RTF, custom UTIs are
// ignored. Capped at 50 items and 24h TTL (whichever is more
// restrictive). No persistence — the list is discarded when the process
// exits, by user request.
//
// Pasteboard hygiene:
//   • Skips items marked with the de-facto "concealed/transient/auto-
//     generated" UTIs that password managers and one-shot copy buttons
//     set so we don't archive secrets.
//   • Re-uses the existing changeCount when writing back so the next
//     poll doesn't re-capture our own write as a fresh entry.
#pragma once

#import <Cocoa/Cocoa.h>

typedef NS_ENUM(NSInteger, MPClipboardKind) {
    MPClipboardKindText       = 0,
    MPClipboardKindImage      = 1,
    // A copied color literal — hex (#RGB / #RRGGBB / #RRGGBBAA) or an
    // rgb()/rgba() string. Text-backed (so paste-back is the literal), but
    // rendered with a swatch instead of a doc glyph.
    MPClipboardKindColor      = 2,
    // A screenshot — an image captured to disk by the system screenshot tool
    // and copied as a file URL (or pasted from the floating thumbnail). Same
    // backing as Image but carries a filename for the row label.
    MPClipboardKindScreenshot = 3,
};

extern NSNotificationName const MPClipboardDidChangeNotification;

@interface MPClipboardItem : NSObject
@property (nonatomic, readonly) MPClipboardKind kind;
// Text- and Color-kind. Trimmed-non-empty when set. For Color this is the
// literal copied string (e.g. "#0A84FF") — what gets pasted back.
@property (nonatomic, readonly, copy)   NSString *text;
// Image- and Screenshot-kind. Full-fidelity copy used for paste-back.
@property (nonatomic, readonly, strong) NSImage  *image;
// Image- and Screenshot-kind. Pre-scaled ~36pt thumbnail kept hot for the
// row UI.
@property (nonatomic, readonly, strong) NSImage  *thumbnail;
@property (nonatomic, readonly, strong) NSDate   *timestamp;
// Image- and Screenshot-kind. Original pixel dimensions for the row label.
@property (nonatomic, readonly)         NSSize    pixelSize;
// Color-kind only. The parsed swatch color (nil for non-color items).
@property (nonatomic, readonly, strong) NSColor  *color;
// Screenshot-kind only. The capture's file name shown in the row label.
@property (nonatomic, readonly, copy)   NSString *fileName;

- (void)writeToPasteboard:(NSPasteboard *)pb;
@end

@interface MPClipboardMonitor : NSObject
+ (instancetype)sharedMonitor;

// Idempotent. Starts the polling timer on the main queue.
- (void)start;

// Idempotent. Cancels the polling timer so no further pasteboard reads
// happen. Captured history is left intact; call when the Clipboard
// launcher tool is turned OFF.
- (void)stop;

// Newest first. Eviction (TTL + cap) is applied on every read so callers
// never see stale entries even between captures.
- (NSArray<MPClipboardItem *> *)items;

// Writes the item back to the general pasteboard and bumps it to the
// front of our in-memory list. The next poll tick will see the matching
// changeCount and skip re-capture.
- (void)useItem:(MPClipboardItem *)item;
@end
