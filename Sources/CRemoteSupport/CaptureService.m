#import "RemoteSupport.h"
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

static NSString *const service = @"local.iprc1000.capture";

@protocol IPRCCapture
- (void)probe:(void (^)(BOOL))reply;
- (void)openRemote:(NSString *)address reply:(void (^)(NSFileHandle *))reply;
@end

// Both ends run the same signed executable. A bundle identifier alone is not an identity.
static NSString *peerRequirement(void) {
    SecCodeRef code = NULL;
    CFDictionaryRef info = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &code) != errSecSuccess) return nil;
    OSStatus result = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
    CFRelease(code);
    if (result != errSecSuccess) return nil;
    NSDictionary *details = CFBridgingRelease(info);
    NSData *hash = details[(__bridge NSString *)kSecCodeInfoUnique];
    if (hash.length != 20) return nil;
    NSMutableString *hex = [NSMutableString string];
    const unsigned char *bytes = hash.bytes;
    for (NSUInteger i = 0; i < hash.length; ++i) [hex appendFormat:@"%02x", bytes[i]];
    return [NSString stringWithFormat:@"identifier \"local.iprc1000.adapter\" and cdhash H\"%@\"", hex];
}

@interface IPRCListener : NSObject <NSXPCListenerDelegate, IPRCCapture>
@property(nonatomic) int (*capture)(const char *, int);
@property(atomic) BOOL busy;
@end

@implementation IPRCListener
- (void)probe:(void (^)(BOOL))reply { reply(self.busy); }
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    struct stat console;
    if (stat("/dev/console", &console) != 0 || !console.st_uid ||
        connection.effectiveUserIdentifier != console.st_uid) return NO;
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(IPRCCapture)];
    connection.exportedObject = self;
    [connection resume];
    return YES;
}

- (void)openRemote:(NSString *)address reply:(void (^)(NSFileHandle *))reply {
    if (self.busy) { reply(nil); return; }
    if (address.length != 12 || [address rangeOfCharacterFromSet:
        [[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEF"] invertedSet]].location != NSNotFound) {
        reply(nil);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        int pair[2];
        if (self.busy || socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) { reply(nil); return; }
        self.busy = YES;
        fcntl(pair[0], F_SETFD, FD_CLOEXEC);
        fcntl(pair[1], F_SETFD, FD_CLOEXEC);
        NSFileHandle *channel = [[NSFileHandle alloc] initWithFileDescriptor:pair[1] closeOnDealloc:YES];
        reply(channel);
        // Let XPC release its copy before the synchronous capture loop starts.
        int fd = pair[0];
        dispatch_async(dispatch_get_main_queue(), ^{
            int result = self.capture(address.UTF8String, fd);
            close(fd);
            exit(result);
        });
    });
}
@end

int iprc_service_run(int (*capture)(const char *, int)) {
    NSString *requirement = peerRequirement();
    if (!requirement || geteuid() != 0) return 77;
    NSXPCListener *listener = [[NSXPCListener alloc] initWithMachServiceName:service];
    IPRCListener *delegate = [IPRCListener new];
    delegate.capture = capture;
    listener.delegate = delegate;
    [listener setConnectionCodeSigningRequirement:requirement];
    [listener resume];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!delegate.busy) exit(0);
    });
    [[NSRunLoop mainRunLoop] addPort:[NSMachPort port] forMode:NSDefaultRunLoopMode];
    [[NSRunLoop mainRunLoop] run];
    [listener invalidate];
    return 0;
}

static int requestService(const char *address, int *descriptor) {
    *descriptor = -1;
    NSString *requirement = peerRequirement();
    if (!requirement || geteuid() == 0) return -1005;
    NSXPCConnection *connection = [[NSXPCConnection alloc] initWithMachServiceName:service
        options:NSXPCConnectionPrivileged];
    [connection setCodeSigningRequirement:requirement];
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(IPRCCapture)];
    [connection resume];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSFileHandle *channel = nil;
    __block int failure = -1005;
    id<IPRCCapture> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        dispatch_semaphore_signal(done);
    }];
    if (!address) {
        [proxy probe:^(BOOL busy) {
            failure = busy ? -1006 : 0;
            dispatch_semaphore_signal(done);
        }];
    } else [proxy openRemote:@(address) reply:^(NSFileHandle *handle) {
        channel = handle;
        if (!handle) failure = -1006;
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC)) != 0) {
        [connection invalidate];
        return -1007;
    }
    if (channel) *descriptor = fcntl(channel.fileDescriptor, F_DUPFD_CLOEXEC, 3);
    [connection invalidate];
    return *descriptor < 0 ? failure : 0;
}

int iprc_service_probe(void) {
    int unused;
    return requestService(NULL, &unused);
}

int iprc_service_open(const char *address, int *descriptor) {
    return requestService(address, descriptor);
}
