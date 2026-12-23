#include "RemoteSupport.h"
#include <dlfcn.h>
#include <pthread.h>

typedef CFTypeRef (*CopyEvent)(CGEventRef);
typedef uint64_t (*SenderID)(CFTypeRef);
static CopyEvent copy_event;
static SenderID sender_id;

static void load_sender_functions(void) {
    copy_event = (CopyEvent)dlsym(RTLD_DEFAULT, "CGEventCopyIOHIDEvent");
    sender_id = (SenderID)dlsym(RTLD_DEFAULT, "IOHIDEventGetSenderID");
}

int iprc_event_sender_available(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, load_sender_functions);
    return copy_event && sender_id;
}

uint64_t iprc_event_sender_id(CGEventRef event) {
    if (!iprc_event_sender_available()) return 0;
    CFTypeRef hid_event = copy_event(event);
    if (!hid_event) return 0;
    uint64_t result = sender_id(hid_event);
    CFRelease(hid_event);
    return result;
}
