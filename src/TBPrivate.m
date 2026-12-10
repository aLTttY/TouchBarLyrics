#import "TBPrivate.h"

void (*tbl_DFRSetControlStripPresence)(id, BOOL) = NULL;
BOOL (*tbl_DFRGetControlStripPresence)(id) = NULL;
void (*tbl_DFRCloseBox)(BOOL) = NULL;

BOOL TBLoadDFRFoundation(void) {
    static BOOL loaded = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY);
        if (!h) return;
        tbl_DFRSetControlStripPresence = (void (*)(id, BOOL))dlsym(h, "DFRElementSetControlStripPresenceForIdentifier");
        tbl_DFRGetControlStripPresence = (BOOL (*)(id))dlsym(h, "DFRElementGetControlStripPresenceForIdentifier");
        tbl_DFRCloseBox = (void (*)(BOOL))dlsym(h, "DFRSystemModalShowsCloseBoxWhenFrontMost");
        loaded = tbl_DFRSetControlStripPresence && tbl_DFRCloseBox
            && [NSTouchBarItem respondsToSelector:@selector(addSystemTrayItem:)]
            && [NSTouchBarItem respondsToSelector:@selector(removeSystemTrayItem:)]
            && [NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:systemTrayItemIdentifier:)];
    });
    return loaded;
}
