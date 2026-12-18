#import <Foundation/Foundation.h>

// A string kept as a generic password under service and account, readable after the first unlock, on this
// device only. Read answers nil when there is none or it is empty. Write deletes what is there, then adds
// `value` unless it is empty; a failed add is logged as "<tag>: the key could not be kept (status)".
NSString *SGKeychainRead(NSString *service, NSString *account);
void SGKeychainWrite(NSString *service, NSString *account, NSString *value, NSString *tag);
