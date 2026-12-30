#define main voiceDuckAgentMain
#include "main.m"
#undef main
#include <assert.h>
int main(void) {
    @autoreleasepool {
        for (NSString *s in @[
                 @"com.bytedance.douyin.desktop.helper", @"com.bilibili.bilibiliPC.helper",
                 @"com.microsoft.edgemac.helper", @"com.apple.WebKit.GPU", @"com.apple.Music",
                 @"com.tencent.qqmusic", @"com.apple.QuickTimePlayerX", @"org.example.future-player"
             ]) {
            assert(!protectedOutput(s, 999999));
            assert(!isInput(s));
        }
        assert(!protectedOutput(nil, 999999));
        assert(protectedOutput(nil, getpid()));
        assert(protectedOutput(@"com.apple.VoiceOver", 999999));
        assert(protectedOutput(@"com.apple.notificationcenterui", 999999));
        assert(protectedOutput(@"com.tencent.inputmethod.wetype", 999999));
        assert(isInput(@"com.tencent.inputmethod.wetype"));
        assert(!streamStalled(NO, NO, YES, 0.9));
        assert(!streamStalled(NO, NO, NO, 2.0));
        assert(!streamStalled(YES, NO, NO, 0.8));
        assert(streamStalled(YES, NO, YES, 0.9));
        assert(streamStalled(NO, YES, NO, 1.3));
        puts("Routing and idle timeout tests passed");
        return 0;
    }
}
