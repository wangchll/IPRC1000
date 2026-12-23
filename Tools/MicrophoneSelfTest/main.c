// Exercise the packaged HAL plug-in directly, without installing it or touching Core Audio services.
#include <CoreAudio/AudioServerPlugIn.h>
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

enum { device = 3, input = 4, output = 7 }; // BlackHole 0.7.3 object IDs

static void checkString(AudioServerPlugInDriverRef driver, UInt32 selector, CFStringRef expected) {
    AudioObjectPropertyAddress address = {selector, kAudioObjectPropertyScopeGlobal, 0};
    CFStringRef value = NULL;
    UInt32 size = 0;
    assert((*driver)->GetPropertyData(driver, device, getpid(), &address, 0, NULL,
                                      sizeof(value), &size, &value) == 0);
    assert(value && CFEqual(value, expected));
    CFRelease(value);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    void *bundle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!bundle) { fprintf(stderr, "%s\n", dlerror()); return 1; }
    void *(*create)(CFAllocatorRef, CFUUIDRef) = dlsym(bundle, "BlackHole_Create");
    assert(create);
    AudioServerPlugInDriverRef driver = create(NULL, kAudioServerPlugInTypeUUID);
    assert(driver);
    checkString(driver, kAudioDevicePropertyDeviceUID, CFSTR("IPRC1000Mic2ch_UID"));
    checkString(driver, kAudioObjectPropertyName, CFSTR("IPRC1000 Mic"));
    assert((*driver)->StartIO(driver, device, 1) == 0);
    AudioServerPlugInIOCycleInfo cycle = {0};
    cycle.mInputTime.mSampleTime = cycle.mOutputTime.mSampleTime = 1024;
    float sent[512] = {0.5f, -0.25f}, received[512] = {0};
    sent[511] = 0.75f;
    assert((*driver)->DoIOOperation(driver, device, output, 1, kAudioServerPlugInIOOperationWriteMix,
                                    256, &cycle, sent, NULL) == 0);
    assert((*driver)->DoIOOperation(driver, device, input, 1, kAudioServerPlugInIOOperationReadInput,
                                    256, &cycle, received, NULL) == 0);
    assert(!memcmp(sent, received, sizeof(sent)));
    assert((*driver)->StopIO(driver, device, 1) == 0);
    puts("MIC PASS: device identity and stereo PCM round trip");
}
