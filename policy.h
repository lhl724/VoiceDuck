#pragma once
// Core Audio describes streams by process, not by media type. Exclude only
// the trigger, the replayer, and known system alert / accessibility producers.
static BOOL isInput(NSString *s) {
    return [s isEqualToString:@"com.tencent.inputmethod.wetype"];
}
static BOOL protectedOutput(NSString *s, pid_t pid) {
    if (pid == getpid() || isInput(s))
        return YES;
    return [s isEqualToString:@"local.wetype.douyinmute"] ||
           [s hasPrefix:@"com.tencent.inputmethod.wetype."] ||
           [s hasPrefix:@"com.apple.VoiceOver"] || [s hasPrefix:@"com.apple.accessibility."] ||
           [s isEqualToString:@"com.apple.notificationcenterui"] ||
           [s isEqualToString:@"com.apple.UserNotificationCenter"] ||
           [s isEqualToString:@"com.apple.systemuiserver"];
}
