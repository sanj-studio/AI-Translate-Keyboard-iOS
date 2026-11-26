#import <UIKit/UIKit.h>
#include <uuid/uuid.h>

// Keep the SDK's nonnull NSUUID getter on the Objective-C side of the boundary.
BOOL AICTReadHostDocumentIdentifier(id _Nonnull proxy, uuid_t * _Nonnull bytes);
