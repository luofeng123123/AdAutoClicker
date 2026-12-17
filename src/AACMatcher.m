#import "AACMatcher.h"
#import "AACUtil.h"

static NSString *AACTextBase(NSString *normalized) {
    NSRange range = [normalized rangeOfString:@"#"];
    if (range.location == NSNotFound) {
        return normalized;
    }
    return [normalized substringToIndex:range.location];
}

/// Stable identity token for a candidate, intentionally independent of position and countdown digits.
/// "跳过 3" / "跳过#" / "跳过#秒" -> "跳过"; "#s跳过" -> "跳过".
static NSString *AACActionToken(NSString *normalized) {
    if (normalized.length == 0) {
        return @"";
    }
    NSString *base = AACTextBase(normalized);
    if (base.length > 0) {
        return base;
    }
    NSRange hash = [normalized rangeOfString:@"#"];
    if (hash.location == NSNotFound) {
        return normalized;
    }
    NSString *rest = [normalized substringFromIndex:hash.location + 1];
    rest = [rest stringByReplacingOccurrencesOfString:@"#" withString:@""];
    for (NSString *unit in @[@"秒后", @"s后", @"秒", @"s"]) {
        if ([rest hasPrefix:unit] && rest.length > unit.length) {
            rest = [rest substringFromIndex:unit.length];
            break;
        }
    }
    return rest;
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
        // Note: text is normalized before this check, so digit runs are already '#'.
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

+ (AACMatch *)evaluateView:(UIView *)view
                    window:(UIWindow *)window
                    config:(AACConfig *)config
                 adContext:(AACAdContext *)adContext {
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
    BOOL exactTextHit = NO;
    NSString *actionToken = AACActionToken(normText);
    if (normText.length > 0) {
        for (NSString *target in [config arrayForKey:@"targetTexts"]) {
            if (![target isKindOfClass:[NSString class]]) {
                continue;
            }
            NSString *normalizedTarget = AACNormalizeText(target);
            if (normalizedTarget.length == 0) {
                continue;
            }
            if ([normText containsString:normalizedTarget]) {
                textHit = YES;
                if ([normText isEqualToString:normalizedTarget] || [actionToken isEqualToString:normalizedTarget]) {
                    exactTextHit = YES;
                }
            }
            if (textHit && exactTextHit) {
                break;
            }
        }
    }

    NSArray *countdownPatterns = [config arrayForKey:@"countdownPatterns"];
    BOOL countdownPatternHit = [config boolForKey:@"detectCountdownLabels"]
        && AACTextMatchesPatterns(rawText, countdownPatterns);
    BOOL countdown = AACHasCountdown(normText) || countdownPatternHit;
    // A splash ad that lives in its own window above UIWindowLevelNormal; main app content is normally level 0.
    BOOL highLevelWindow = window.windowLevel > 0.5;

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

    CGRect relativeFrame = AACRelativeFrame(view, window);
    CGRect absoluteFrame = [view convertRect:view.bounds toView:window];
    CGFloat relCenterX = relativeFrame.origin.x + relativeFrame.size.width * 0.5;
    CGFloat relCenterY = relativeFrame.origin.y + relativeFrame.size.height * 0.5;
    // Skip/close zones for image-only buttons: top-right, bottom-right, bottom-left. The top-left
    // zone is deliberately excluded because it is where app back buttons usually live.
    BOOL structuralCorner = (relCenterX >= 0.70 && relCenterY <= 0.30)
                         || (relCenterX >= 0.70 && relCenterY >= 0.70)
                         || (relCenterX <= 0.30 && relCenterY >= 0.70);
    CGFloat relArea = relativeFrame.size.width * relativeFrame.size.height;
    BOOL smallButton = (relArea > 0.0 && relArea <= 0.06);
    BOOL buttonSized = (absoluteFrame.size.width >= 16.0 && absoluteFrame.size.height >= 16.0);
    BOOL inAdFocus = (!adContext.focusView || [view isDescendantOfView:adContext.focusView]);

    CGFloat score = 0.0;
    NSMutableArray<NSString *> *reasons = [NSMutableArray array];
    if (textHit) {
        score += 3.0;
        [reasons addObject:@"文本命中"];
    }
    if (exactTextHit) {
        score += 1.0;
        [reasons addObject:@"精确目标"];
    }
    if (countdown) {
        score += 2.0;
        [reasons addObject:@"倒计时"];
    }
    if (contextHit) {
        score += 3.0;
        [reasons addObject:@"广告类名"];
    }
    if (highLevelWindow) {
        score += 1.0;
        [reasons addObject:@"高层级窗口"];
    }
    if (adContext.isAdLayer) {
        score += 3.0;
        [reasons addObject:@"广告层"];
    }
    // Image-only skip/close buttons: no text to match, so rely on the ad layer being recognised
    // plus a button-sized interactive view sitting in a skip zone near a screen corner. Views that
    // DO carry unrelated text (e.g. "隐私政策" links in bottom corners) get no structural bonus.
    if (adContext.isAdLayer && inAdFocus && [config boolForKey:@"detectImageOnlyButtons"] && !inScrollView
        && buttonSized && normText.length == 0) {
        if (structuralCorner) {
            score += 1.0;
            [reasons addObject:@"角落"];
        }
        if (smallButton) {
            score += 1.0;
            [reasons addObject:@"小按钮"];
        }
    }
    // Countdown-style skip labels without "跳过/关闭" (e.g. "广告5s"): only trusted inside an ad
    // layer when the text is short, the view is button-sized and sits in a skip corner. Together
    // with 广告层(+3) + 倒计时(+2) + 角落(+1) + 小按钮(+1) = 7 points, above the default threshold 5.
    BOOL countdownLabel = countdownPatternHit && adContext.isAdLayer && inAdFocus && !inScrollView
        && buttonSized && normText.length > 0 && normText.length <= 16;
    if (countdownLabel) {
        if (structuralCorner) {
            score += 1.0;
            [reasons addObject:@"倒计时角落"];
        }
        if (smallButton) {
            score += 1.0;
            [reasons addObject:@"倒计时小按钮"];
        }
    }
    // A view covering a large part of the window is an ad container (e.g. GDTDLRootView), never a
    // skip/close button: clicking its centre would hit the CTA. Strongly penalise such containers.
    if (relArea > 0.30) {
        score -= 8.0;
        [reasons addObject:@"整屏容器"];
    }

    // Taught rules: class + ancestor chain + VC + text + relative frame.
    NSMutableDictionary *matchedRule = nil;
    BOOL ruleFrameMatched = YES;
    NSString *className = NSStringFromClass([view class]);
    NSString *a11yId = view.accessibilityIdentifier ?: @"";
    NSSet<NSString *> *ancestorSet = [NSSet setWithArray:ancestors];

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
        BOOL ruleHasText = [ruleText isKindOfClass:[NSString class]] && ruleText.length > 0;
        if (ruleHasText && !AACTextsCompatible(normText, ruleText)) {
            continue;
        }

        BOOL frameMatches = YES;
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
                frameMatches = NO;
            }
            if (fabs(relativeFrame.size.width - rw) > 0.12 || fabs(relativeFrame.size.height - rh) > 0.12) {
                frameMatches = NO;
            }
        }
        if (!frameMatches) {
            // Roaming skip buttons: when the control carries the taught text, class + ancestor/VC checks
            // are strong enough, so a moved position must NOT invalidate the rule.
            BOOL allowPositionFree = ruleHasText && [config boolForKey:@"positionFreeRuleMatch"];
            if (!allowPositionFree) {
                continue;
            }
        }
        matchedRule = rule;
        ruleFrameMatched = frameMatches;
        break;
    }

    if (matchedRule) {
        score += 5.0;
        NSString *ruleName = matchedRule[@"name"];
        [reasons addObject:[NSString stringWithFormat:@"规则:%@", [ruleName isKindOfClass:[NSString class]] && ruleName.length > 0 ? ruleName : @"未命名"]];
        if (!ruleFrameMatched) {
            [reasons addObject:@"位置已变"];
        }
    } else if (inScrollView) {
        score -= 5.0;
        [reasons addObject:@"位于滚动容器"];
    }

    AACMatch *match = [[AACMatch alloc] init];
    match.view = view;
    match.score = score;
    match.rule = matchedRule;
    match.reason = reasons.count > 0 ? [reasons componentsJoinedByString:@"+"] : @"无信号";
    // Identity ignores coordinates and countdown digits so a moving / re-created skip button keeps
    // the same pending key instead of resetting the stability timer forever.
    NSString *ruleToken = matchedRule ? ([matchedRule[@"name"] isKindOfClass:[NSString class]] ? matchedRule[@"name"] : @"rule") : @"-";
    match.key = [NSString stringWithFormat:@"%@|%@|%@|%@", className, actionToken, viewControllerClass, ruleToken];
    return match;
}

@end
