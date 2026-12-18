#import "MaterialSupport.h"

// Core Animation may share these immutable objects between views. Edit copies and
// replace them only when the current OS still exposes every input that we need.
static BOOL isBooleanNumber(NSNumber *number) {
    return CFGetTypeID((__bridge CFTypeRef)number) == CFBooleanGetTypeID();
}

static BOOL valuesMatch(id current, NSNumber *target) {
    if (![current isKindOfClass:NSNumber.class]) return [current isEqual:target];
    NSNumber *number = (NSNumber *)current;
    if (isBooleanNumber(number) != isBooleanNumber(target)) return NO;
    if (isBooleanNumber(number)) return number.boolValue == target.boolValue;
    return fabs(number.doubleValue - target.doubleValue) < 1e-4;
}

static id adjusted(id original, NSDictionary<NSString *, NSNumber *> *settings) {
    if (![original respondsToSelector:@selector(copyWithZone:)]) return nil;
    NSDictionary *existing = [original dictionaryWithValuesForKeys:settings.allKeys];
    BOOL unchanged = YES;
    for (NSString *key in settings) {
        if (!valuesMatch(existing[key], settings[key])) {
            unchanged = NO;
            break;
        }
    }
    if (unchanged) return nil;
    id result = [original copy];
    if (result == original) return nil;
    [result setValuesForKeysWithDictionary:settings];
    return result;
}

static NSUInteger adjustLayer(CALayer *layer) {
    if ([layer isKindOfClass:NSClassFromString(@"CABackdropLayer")]) {
        NSDictionary *optics = @{@"inputInnerRefractionHeight": @13.28, @"inputInnerRefractionAmount": @(-29.88)};
        NSMutableArray *filters = [layer.filters mutableCopy];
        for (NSUInteger i = 0; i < filters.count; i++) {
            id filter = filters[i];
            if (![filter respondsToSelector:NSSelectorFromString(@"inputKeys")]) continue;
            NSArray *inputs = [filter valueForKey:@"inputKeys"];
            if (![inputs isKindOfClass:NSArray.class] ||
                ![[NSSet setWithArray:optics.allKeys] isSubsetOfSet:[NSSet setWithArray:inputs]]) continue;
            id copy = adjusted(filter, optics);
            if (copy) {
                filters[i] = copy;
                layer.filters = filters;
            }
            return 1;
        }
    } else if ([layer isKindOfClass:NSClassFromString(@"CASDFLayer")]) {
        id light = [layer valueForKey:@"effect"];
        if (![light isKindOfClass:NSClassFromString(@"CASDFKeyFillHighlightEffect")]) return 0;
        const double angle = -25 * M_PI / 180;
        id copy = adjusted(light, @{@"keyAngle": @(angle), @"fillAngle": @(M_PI + angle),
                                    @"keyAmount": @0.75, @"fillAmount": @0.75});
        if (copy) [layer setValue:copy forKey:@"effect"];
        return 2;
    }
    return 0;
}

NSUInteger WBAdjustMaterial(CALayer *root) {
    NSUInteger result = 0;
    @try { result = adjustLayer(root); }
    @catch (NSException *exception) { /* Unmodified system material is the fallback. */ }
    for (CALayer *child in [root.sublayers copy]) result |= WBAdjustMaterial(child);
    return result;
}

void WBRefreshGlassAppearance(id view) {
    SEL update = NSSelectorFromString(@"_windowChangedKeyState");
    @try {
        NSMethodSignature *signature = [view methodSignatureForSelector:update];
        if (signature.numberOfArguments != 2 || strcmp(signature.methodReturnType, @encode(void)) != 0 ||
            ![view respondsToSelector:update]) return;
        void (*invoke)(id, SEL) = (void (*)(id, SEL))[view methodForSelector:update];
        if (invoke) invoke(view, update);
    } @catch (NSException *exception) { /* Keep AppKit's current appearance. */ }
}
