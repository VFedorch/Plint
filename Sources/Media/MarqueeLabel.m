#import "MarqueeLabel.h"

@implementation MarqueeLabel {
    NSTextField *_field;   // owns the actual glyphs; we move it around
    NSTimer     *_timer;
    CGFloat      _offset;  // x-position of _field (≤ 0 while scrolling)
    CGFloat      _textW;   // intrinsic width of _field
    NSTimeInterval _phaseStartedAt;
    BOOL         _scrolling; // YES while in the moving phase
}

#pragma mark - Init

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layer.masksToBounds = YES;

        _scrollSpeed  = 24;
        _gap          = 40;
        _initialPause = 1.2;

        _field = [NSTextField labelWithString:@""];
        _field.bezeled = NO;
        _field.editable = NO;
        _field.selectable = NO;
        _field.drawsBackground = NO;
        _field.lineBreakMode = NSLineBreakByClipping;
        _field.maximumNumberOfLines = 1;
        // No autoresizing — we position the field manually each tick.
        _field.translatesAutoresizingMaskIntoConstraints = YES;
        _field.autoresizingMask = NSViewNotSizable;
        [self addSubview:_field];
    }
    return self;
}

- (instancetype)init { return [self initWithFrame:NSZeroRect]; }

- (void)dealloc { [_timer invalidate]; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) {
        [_timer invalidate];
        _timer = nil;
    } else if (_textW > NSWidth(self.bounds) + 0.5) {
        [self ensureTimer];
    }
}

#pragma mark - Properties

- (void)setStringValue:(NSString *)s {
    if ([_stringValue isEqualToString:s]) return;
    _stringValue = [s copy];
    _field.stringValue = s ?: @"";
    [self relayout];
}

- (void)setFont:(NSFont *)f {
    _font = f;
    _field.font = f;
    [self relayout];
}

- (void)setTextColor:(NSColor *)c {
    _textColor = c;
    _field.textColor = c;
}

#pragma mark - Layout

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self relayout];
}

- (void)relayout {
    [_field sizeToFit];
    _textW = NSWidth(_field.frame);
    CGFloat h = NSHeight(self.bounds);

    if (_textW <= NSWidth(self.bounds) + 0.5) {
        // Fits — show static, no animation.
        [_timer invalidate];
        _timer = nil;
        _offset = 0;
        _scrolling = NO;
        _field.frame = NSMakeRect(0, 0, _textW, h);
    } else {
        // Doesn't fit — schedule scroll.
        _offset = 0;
        _scrolling = NO;
        _phaseStartedAt = CFAbsoluteTimeGetCurrent();
        _field.frame = NSMakeRect(_offset, 0, _textW, h);
        [self ensureTimer];
        [self setNeedsDisplay:YES];
    }
}

- (NSSize)intrinsicContentSize {
    return NSMakeSize(NSViewNoIntrinsicMetric, 16);
}

#pragma mark - Animation

- (void)ensureTimer {
    if (_timer.valid) return;
    _timer = [NSTimer timerWithTimeInterval:1.0 / 30.0
                                     target:self
                                   selector:@selector(tick:)
                                   userInfo:nil
                                    repeats:YES];
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    [rl addTimer:_timer forMode:NSDefaultRunLoopMode];
    [rl addTimer:_timer forMode:NSEventTrackingRunLoopMode];
}

- (void)tick:(NSTimer * __unused)t {
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    CGFloat h = NSHeight(self.bounds);

    if (!_scrolling) {
        // Idle phase — wait initialPause before starting to scroll.
        if (now - _phaseStartedAt >= _initialPause) {
            _scrolling = YES;
            _phaseStartedAt = now;
        }
        return;
    }

    _offset -= _scrollSpeed / 30.0;

    // Reset once the trailing edge crosses the gap → wraps back from the right.
    CGFloat resetAt = -(_textW + _gap);
    if (_offset <= resetAt) {
        _offset = 0;
        _scrolling = NO;
        _phaseStartedAt = now;
        _field.frame = NSMakeRect(_offset, 0, _textW, h);
        [self setNeedsDisplay:YES];
        return;
    }

    _field.frame = NSMakeRect(_offset, 0, _textW, h);
    // While scrolling, draw a second copy of the text at offset + textW + gap,
    // so there's no blank moment at the wrap. We achieve this by sub-layer
    // duplication via -drawRect:.
    [self setNeedsDisplay:YES];
}

#pragma mark - Draw

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (!_scrolling || _textW <= 0) return;

    // Duplicate the field's content to the right of itself (offset+textW+gap)
    // so the user sees a seamless loop instead of a blank gap.
    NSDictionary *attrs = @{
        NSFontAttributeName: _field.font ?: [NSFont systemFontOfSize:13],
        NSForegroundColorAttributeName: _textColor ?: [NSColor labelColor],
    };
    NSString *s = _field.stringValue;
    if (s.length == 0) return;
    CGFloat copyX = _offset + _textW + _gap;
    CGFloat h = NSHeight(self.bounds);
    NSSize sz = [s sizeWithAttributes:attrs];
    NSRect r = NSMakeRect(copyX, (h - sz.height) / 2, _textW, sz.height);
    [s drawInRect:r withAttributes:attrs];
}

@end
