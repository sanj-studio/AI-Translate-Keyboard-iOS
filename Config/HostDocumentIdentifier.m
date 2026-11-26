#import "HostDocumentIdentifier.h"

BOOL AICTReadHostDocumentIdentifier(id proxy, uuid_t *bytes) {
    if (![NSThread isMainThread] || ![proxy respondsToSelector:@selector(documentIdentifier)]) {
        return NO;
    }
    id identifier = [(id<UITextDocumentProxy>)proxy documentIdentifier];
    if (![identifier isKindOfClass:[NSUUID class]]) {
        return NO;
    }
    [(NSUUID *)identifier getUUIDBytes:*bytes];
    return YES;
}
