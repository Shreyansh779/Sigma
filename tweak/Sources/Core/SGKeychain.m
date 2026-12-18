#import <Security/Security.h>
#import "SGKeychain.h"
#import "SGLog.h"

static NSDictionary *keyQuery(NSString *service, NSString *account) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: service, (__bridge id)kSecAttrAccount: account};
}

NSString *SGKeychainRead(NSString *service, NSString *account) {
    NSMutableDictionary *query = [keyQuery(service, account) mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &data) != errSecSuccess || !data) return nil;
    NSString *value = [[NSString alloc] initWithData:(__bridge_transfer NSData *)data encoding:NSUTF8StringEncoding];
    return value.length ? value : nil;
}

void SGKeychainWrite(NSString *service, NSString *account, NSString *value, NSString *tag) {
    SecItemDelete((__bridge CFDictionaryRef)keyQuery(service, account));
    if (!value.length) return;
    NSMutableDictionary *item = [keyQuery(service, account) mutableCopy];
    item[(__bridge id)kSecValueData] = [value dataUsingEncoding:NSUTF8StringEncoding];
    item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    if (status != errSecSuccess) SGLog(@"%@: the key could not be kept (%d)", tag, (int)status);
}
