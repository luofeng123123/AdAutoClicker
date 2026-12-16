#import "AACMatcher.h"
#import "AACUtil.h"

static NSString *AACTextBase(NSString *normalized) {
    NSRange range = [normalized rangeOfString:@"#"];
    if (range.location == NSNotFound) {
        return normalized;
    }
    return [normalized substringToIndex:range.location];
}

/// Tolerant comparison for countdown texts such as "跳过 3" -> "跳过#" vs taught "跳过".
static BOOL AACTextsCompatible(NSString *candidate, NSString *rule) {
    if (rule.length == 0) {
        return YES;
    }
    if (candidate.length == 0) {
        return NO;
    }
    if ([candidate isEqualToString:rule]) {
        return YES;
    }
    if ([candidate hasPrefix:rule] && candidate.length - rule.length <= 4) {
        return YES;
    }
    if ([rule hasPrefix:candidate] && rule.length - candidate.length <= 4) {
        return YES;
    }
    NSString *candBase = AACTextBase(candidate);
    NSString *ruleBase = AACTextBase(rule);
    if (ruleBase.length >= 1 && [candidate hasPrefix:ruleBase] && candidate.length - ruleBase.length <= 5) {
        return YES;
    }
    if (candBase.length >= 1 && [rule hasPrefix:candBase] && rule.length - candBase.length <= 5) {
        return YES;
    }
    return NO;
}

static BOOL AACHasCountdown(NSString *normalized) {
    if (normalized.length == 0) {
        return NO;
    }
    static NSRegularExpression *patternAfter, *patternBefore, *patternWithUnit;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        patternAfter = [NSRegularExpression regularExpressionWithPattern:@"(跳过|关闭|skip|close)[^a-z]{0,4}#" options:0 error:nil];
        patternBefore = [NSRegularExpression regularExpressionWithPattern:@"#[^a-z]{0,4}(跳过|关闭|skip|close)" options:0 error:nil];
        patternWithUnit = [NSRegularExpression regularExpressionWithPattern:@"#[a-z]?(跳过|关闭|skip|close)" options:0 error:nil];
    });
    NSRange full = NSMakeRange(0, normalized.length);
    if ([patternAfter firstMatchInString:normalized options:0 range:full]) {
        return YES;
    }
    if ([patternBefore firstMatchInString:normalized options:0 range:full]) {
        return YES;
    }
    return [patternWithUnit firstMatchInString:normalized options:0 range:full] != nil;
}

@implementation AACMatcher

+ (AACMatch *)evaluateView:(UIView *)view window:(UIWindow *)window config:(AACConfig *)config {
    if (!view || !window || !config) {
        return nil;
    }

    NSString *rawText = AACExtractText(view);
    NSString *normText = AACNormalizeText(rawText);

    // Risky keywords veto everything, including taught rules.
    for (NSString *word in [config arrayForKey:@"riskyWords"]) {
        if (![word isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *normalizedWord = AACNormalizeText(word);
        if (normalizedWord.length > 0 && [normText containsString:normalizedWord]) {
            return nil;
        }
    }

    BOOL textHit = NO;
    if (normText.length > 0) {
        for (NSString *target in [config arrayForKey:@"targetTexts"]) {
            if (![target isKindOfClass:[NSString class]]) {
                continue;
            }
            NSString *normalizedTarget = AACNormalizeText(target);
            if (normalizedTarget.length > 0 && [normText containsString:normalizedTarget]) {
                textHit = YES;
                break;
            }
        }
    }

    BOOL countdown = AACHasCountdown(normText);

    NSArray<NSString *> *ancestors = AACAncestorClasses(view);
    NSString *viewControllerClass = AACViewControllerClassForView(view);
    NSMutableString *classBlob = [NSMutableString stringWithString:NSStringFromClass([view class])];
    for (NSString *name in ancestors) {
        [classBlob appendFormat:@"|%@", name];
    }
    if (viewControllerClass.length > 0) {
        [classBlob appendFormat:@"|%@", viewControllerClass];
    }
    NSString *lowerBlob = classBlob.lowercaseString;

    BOOL contextHit = NO;
    for (NSString *keyword in [config arrayForKey:@"classKeywords"]) {
        if (![keyword isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *lowerKeyword = keyword.lowercaseString;
        if (lowerKeyword.length > 0 && [lowerBlob containsString:lowerKeyword]) {
            contextHit = YES;
            break;
        }
    }

    BOOL inScrollView = NO;
    for (UIView *parent = view.superview; parent; parent = parent.superview) {
        if ([parent isKindOfClass:[UIScrollView class]]) {
            inScrollView = YES;
            break;
        }
    }

    CGFloat score = 0.0;
    NSMutableArray<NSString *> *reasons = [NSMutableArray array];
    if (textHit) {
        score += 3.0;
        [reasons addObject:@"文本命中"];
    }
    if (countdown) {
        score += 2.0;
        [reasons addObject:@"倒计时"];
    }
    if (contextHit) {
        score += 3.0;
        [reasons addObject:@"广告类名"];
    }

    // Taught rules: class + ancestor chain + VC + text + relative frame.
    NSMutableDictionary *matchedRule = nil;
    NSString *className = NSStringFromClass([view class]);
    NSString *a11yId = view.accessibilityIdentifier ?: @"";
    NSSet<NSString *> *ancestorSet = [NSSet setWithArray:ancestors];
    CGRect relativeFrame = AACRelativeFrame(view, window);

    for (NSMutableDictionary *rule in [config rules]) {
        if (![rule isKindOfClass:[NSMutableDictionary class]]) {
            continue;
        }
        if (![rule[@"enabled"] boolValue]) {
            continue;
        }
        NSString *ruleClass = rule[@"controlClass"];
        if (![ruleClass isKindOfClass:[NSString class]] || ![ruleClass isEqualToString:className]) {
            continue;
        }
        NSString *ruleA11y = rule[@"a11yId"];
        if ([ruleA11y isKindOfClass:[NSString class]] && ruleA11y.length > 0 && ![ruleA11y isEqualToString:a11yId]) {
            continue;
        }
        NSArray *ruleAncestors = rule[@"ancestors"];
        if ([ruleAncestors isKindOfClass:[NSArray class]] && ruleAncestors.count > 0) {
            NSInteger hitCount = 0;
            for (NSString *name in ruleAncestors) {
                if ([name isKindOfClass:[NSString class]] && [ancestorSet containsObject:name]) {
                    hitCount++;
                }
            }
            if ((CGFloat)hitCount / (CGFloat)ruleAncestors.count < 0.6) {
                continue;
            }
        }
        NSString *ruleVc = rule[@"vcClass"];
        if ([ruleVc isKindOfClass:[NSString class]] && ruleVc.length > 0 && ![ruleVc isEqualToString:viewControllerClass]) {
            continue;
        }
        NSString *ruleText = rule[@"textNorm"];
        if ([ruleText isKindOfClass:[NSString class]] && ruleText.length > 0 && !AACTextsCompatible(normText, ruleText)) {
            continue;
        }
        NSArray *ruleFrame = rule[@"relFrame"];
        if ([ruleFrame isKindOfClass:[NSArray class]] && ruleFrame.count == 4) {
            CGFloat rx = [ruleFrame[0] doubleValue];
            CGFloat ry = [ruleFrame[1] doubleValue];
            CGFloat rw = [ruleFrame[2] doubleValue];
            CGFloat rh = [ruleFrame[3] doubleValue];
            CGFloat cx = relativeFrame.origin.x + relativeFrame.size.width * 0.5;
            CGFloat cy = relativeFrame.origin.y + relativeFrame.size.height * 0.5;
            CGFloat rcx = rx + rw * 0.5;
            CGFloat rcy = ry + rh * 0.5;
            if (fabs(cx - rcx) > 0.12 || fabs(cy - rcy) > 0.12) {
                continue;
            }
            if (fabs(relativeFrame.size.width - rw) > 0.12 || fabs(relativeFrame.size.height - rh) > 0.12) {
                continue;
            }
        }
        matchedRule = rule;
        break;
    }

    if (matchedRule) {
        score += 5.0;
        NSString *ruleName = matchedRule[@"name"];
        [reasons addObject:[NSString stringWithFormat:@"规则:%@", [ruleName isKindOfClass:[NSString class]] && ruleName.length > 0 ? ruleName : @"未命名"]];
    } else if (inScrollView) {
        score -= 5.0;
        [reasons addObject:@"位于滚动容器"];
    }

    AACMatch *match = [[AACMatch alloc] init];
    match.view = view;
    match.score = score;
    match.rule = matchedRule;
    match.reason = reasons.count > 0 ? [reasons componentsJoinedByString:@"+"] : @"无信号";
    match.key = [NSString stringWithFormat:@"%@|%@|%.2f,%.2f,%.2f,%.2f",
                 className, normText,
                 relativeFrame.origin.x, relativeFrame.origin.y,
                 relativeFrame.size.width, relativeFrame.size.height];
    return match;
}

@end
