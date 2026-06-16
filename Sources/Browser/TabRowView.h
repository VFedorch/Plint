// TabRowView — single tab row in the browser preview list.
//   • Globe SF symbol on the left
//   • MarqueeLabel center (auto-scrolls long titles)
//   • × close button on the right, visible only on hover
//   • Active tab rendered bold + highlighted background
#pragma once

#import <Cocoa/Cocoa.h>
#import "MPHoverRowView.h"

@interface TabRowView : MPHoverRowView
@property (nonatomic, copy)  NSString *titleText;
@property (nonatomic) BOOL isActive;
// When NO, the hairline separator at the top of the row is hidden.
// Used by the container view to suppress it on the first row of a tab list.
@property (nonatomic) BOOL showsTopSeparator;
@property (nonatomic, copy)  void (^onClick)(void);
@property (nonatomic, copy)  void (^onClose)(void);
@end
