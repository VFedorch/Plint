// SnippetStore.h — persistent store for user-saved text snippets.
//
// Snippets are deliberately-saved reusable text blocks (terminal commands,
// email templates, boilerplate) — the counterpart to the ephemeral clipboard
// history. Unlike the clipboard, snippets survive across launches: the store
// serialises to a JSON file in Application Support.
//
// Each snippet has a title, a body, a category, and a pinned (favorite) flag.
// The store keeps them newest-first within their insertion order; the UI is
// responsible for floating pinned items to the top.
#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Seed-only category helpers. Categories shown in the UI are not fixed here:
// they are derived from categories that actually exist in saved snippets.
// "All" is a UI-only filter, not a real category a snippet can belong to.
extern NSString *const MPSnippetCategoryTerminal;
extern NSString *const MPSnippetCategoryEmail;
extern NSString *const MPSnippetCategoryDeveloper;
extern NSString *const MPSnippetCategoryText;

// Ordered list of categories present in saved snippets (excludes the "All"
// filter pseudo-entry).
NSArray<NSString *> *MPSnippetAllCategories(void);

// JSON storage path:
//   ~/Library/Application Support/Plint/snippets.json
NSURL *MPSnippetsFileURL(void);
// Ensure the JSON file exists. Creates missing parent directories and writes
// an empty array when needed.
void MPSnippetsEnsureFileExists(void);

// Human-readable label + SF Symbol name for a category key.
NSString *MPSnippetCategoryDisplayName(NSString *category);
NSString *MPSnippetCategorySymbolName(NSString *category);

#pragma mark - MPSnippet

@interface MPSnippet : NSObject
@property (nonatomic, copy)   NSString *title;
@property (nonatomic, copy)   NSString *body;
@property (nonatomic, copy)   NSString *category;
@property (nonatomic)         BOOL      pinned;
@end

#pragma mark - MPSnippetStore

// Posted (on the main thread) whenever the snippet list changes — add,
// delete, edit, or pin toggle. The launcher observes this to rebuild rows
// and refresh the sidebar count.
extern NSNotificationName const MPSnippetsDidChangeNotification;

@interface MPSnippetStore : NSObject
+ (instancetype)sharedStore;

// Re-read snippets.json from disk. Used by launcher-open flow so edits done in
// external editors are reflected immediately without app restart.
- (void)reloadFromDisk;

// All snippets, pinned-first then by insertion order (newest additions last
// within each group — see -addSnippet…). Never nil.
- (NSArray<MPSnippet *> *)snippets;

// Snippets in `category`, same ordering. Pass nil/"all" for everything.
- (NSArray<MPSnippet *> *)snippetsInCategory:(nullable NSString *)category;

// Create + persist a new snippet, inserted at the front of its group.
// Returns the created snippet (already saved). Empty title/body are rejected
// (returns nil).
- (nullable MPSnippet *)addSnippetWithTitle:(NSString *)title
                                       body:(NSString *)body
                                   category:(NSString *)category;

- (void)removeSnippet:(MPSnippet *)snippet;
- (void)setPinned:(BOOL)pinned forSnippet:(MPSnippet *)snippet;

// Legacy no-op (kept only to avoid touching older callers): snippets are now
// fully user-managed via snippets.json and are never auto-seeded.
- (void)seedDefaultsIfFirstRun;
@end

NS_ASSUME_NONNULL_END
