#import <QuartzCore/QuartzCore.h>

/// Applies optical adjustments to our own glass layers. Unknown layer formats are skipped.
NSUInteger WBAdjustMaterial(CALayer * _Nonnull root);

/// Re-evaluate the material after a non-key panel is ordered in, when supported.
void WBRefreshGlassAppearance(id _Nonnull view);
