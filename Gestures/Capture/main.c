#include "GestureRecognizer.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// Undocumented Apple contact record used by MultitouchSupport on 64-bit macOS.
// pathID identifies a contact for its lifetime. Only read verified fields.
typedef struct {
    int32_t frame;
    double timestamp;
    int32_t pathID;
    int32_t phase;
    int32_t fingerID;
    int32_t handID;
    float x, y;
    uint8_t unused[56];
} MTContact;
_Static_assert(sizeof(MTContact) == 96 && offsetof(MTContact, x) == 32, "unexpected MT contact ABI");

typedef int32_t (*FrameCallback)(const void *, const MTContact *, int32_t, double, int32_t);
typedef struct {
    const void *device;
    PadRecognizer *recognizer;
    double lastPreview;
    size_t lastCount;
    size_t previousDown;
    double sequenceBegan;
    bool invalidSequence;
    uint32_t previousProgress;
    int32_t lastFrame;
    double lastTime;
    bool hasFrame;
    bool requireFreshStart;
} Device;

static Device devices[16];
static size_t deviceCount;
static bool preview;
static pthread_mutex_t frameLock = PTHREAD_MUTEX_INITIALIZER;
static CFArrayRef retainedDevices;
static io_iterator_t arrivalIterator, removalIterator;
static dispatch_source_t parentPipe;

static void emit(const char *line, size_t bytes) {
    // Each message fits in PIPE_BUF and is atomic. A slow UI cannot stall the hardware callback.
    if (bytes > PIPE_BUF) return;
    if (write(STDOUT_FILENO, line, bytes) < 0 && errno == EPIPE) _exit(0);
}

static bool isTrackpad(io_service_t service) {
    if (!service) return false;
    CFTypeRef pairs = IORegistryEntryCreateCFProperty(service, CFSTR("DeviceUsagePairs"), NULL, 0);
    bool found = false;
    if (pairs && CFGetTypeID(pairs) == CFArrayGetTypeID()) {
        for (CFIndex i = 0; i < CFArrayGetCount(pairs); i++) {
            CFDictionaryRef pair = CFArrayGetValueAtIndex(pairs, i);
            if (CFGetTypeID(pair) != CFDictionaryGetTypeID()) continue;
            CFNumberRef p = CFDictionaryGetValue(pair, CFSTR("DeviceUsagePage"));
            CFNumberRef u = CFDictionaryGetValue(pair, CFSTR("DeviceUsage"));
            int page = 0, usage = 0;
            if (p && u && CFGetTypeID(p) == CFNumberGetTypeID() && CFGetTypeID(u) == CFNumberGetTypeID()) {
                CFNumberGetValue(p, kCFNumberIntType, &page);
                CFNumberGetValue(u, kCFNumberIntType, &usage);
                if (page == 13 && usage == 5) { found = true; break; }
            }
        }
    }
    if (pairs) CFRelease(pairs);
    if (!found) {
        CFTypeRef product = IORegistryEntryCreateCFProperty(service, CFSTR("Product"), NULL, 0);
        if (product && CFGetTypeID(product) == CFStringGetTypeID())
            found = CFStringFind(product, CFSTR("trackpad"), kCFCompareCaseInsensitive).location != kCFNotFound;
        if (product) CFRelease(product);
    }
    return found;
}

static void observe(Device *d, size_t index, const MTContact *raw, int32_t count, double time, int32_t frame) {
    PadContact contacts[32];
    size_t samples = 0, down = 0;
    bool allNew = true;
    bool valid = count >= 0 && count <= 32 && (count == 0 || raw) && isfinite(time);
    if (d->hasFrame && d->previousDown && (time < d->lastTime ||
        (frame != d->lastFrame && time - d->lastTime > 0.4))) valid = false;
    d->hasFrame = true;
    d->lastFrame = frame;
    d->lastTime = time;
    for (int32_t i = 0; valid && i < count; i++) {
        const MTContact *p = &raw[i];
        if (p->phase < 0 || p->phase > 7) { valid = false; break; }
        // End-of-contact and hover positions are not down samples. A break record
        // can coexist with a new make record or carry a sentinel position.
        if (p->phase != 3 && p->phase != 4) continue;
        if (!isfinite(p->x) || !isfinite(p->y) || p->x < -0.02 || p->x > 1.02 || p->y < -0.02 || p->y > 1.02) {
            valid = false;
            break;
        }
        contacts[samples++] = (PadContact){ (uint32_t)p->pathID, 1, p->x, p->y };
        if (p->phase == 4) allNew = false;
        down++;
    }
    if (!valid) {
        pad_recognizer_reset(d->recognizer);
        d->invalidSequence = true;
        d->previousDown = 0;
        d->lastCount = 0;
        if (preview) {
            char message[96];
            double now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9;
            int length = snprintf(message, sizeof(message), "F %zu 0 %.6f %.6f %u\n",
                                  index, now, now, pad_four_progress(d->recognizer));
            emit(message, (size_t)length);
        }
        return;
    }
    if (d->requireFreshStart) {
        // On a source change, a touching (phase 4) path may belong to the old
        // application. Admit only an observed lift or exclusively new makes.
        d->requireFreshStart = false;
        if (down && !allNew) d->invalidSequence = true;
    }
    if (d->invalidSequence) {
        if (down) return;
        d->invalidSequence = false;
    }
    PadGesture gesture = pad_recognizer_observe(d->recognizer, contacts, samples, time);
    double uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9;
    if (down && !d->previousDown) d->sequenceBegan = uptime;
    d->previousDown = down;
    uint32_t progress = pad_four_progress(d->recognizer);
    if (!preview && gesture == PadGestureNone) return;
    if (preview && gesture == PadGestureNone && down == d->lastCount && progress == d->previousProgress &&
        (!down || uptime - d->lastPreview < 1.0 / 30.0)) return;

    char line[1536];
    int len = snprintf(line, sizeof(line), "F %zu %u %.6f %.6f %u", index, gesture, uptime, d->sequenceBegan, progress);
    if (preview) {
        for (size_t i = 0; i < samples; i++) {
            if (contacts[i].down)
                len += snprintf(line + len, sizeof(line) - (size_t)len, " %.4f %.4f", contacts[i].x, contacts[i].y);
        }
    }
    line[len++] = '\n';
    emit(line, (size_t)len);
    d->previousProgress = progress;
    d->lastPreview = uptime;
    d->lastCount = down;
}

static int32_t frameCallback(const void *device, const MTContact *raw, int32_t count, double time, int32_t frame) {
    pthread_mutex_lock(&frameLock);
    for (size_t i = 0; i < deviceCount; i++) {
        if (devices[i].device == device) { observe(&devices[i], i, raw, count, time, frame); break; }
    }
    pthread_mutex_unlock(&frameLock);
    return 0; // pass through to the system gesture recognizer on macOS 27
}

static bool drain(io_iterator_t iterator) {
    io_object_t item;
    bool changed = false;
    while ((item = IOIteratorNext(iterator))) {
        IOObjectRelease(item);
        changed = true;
    }
    return changed;
}
static void topologyChanged(void *context, io_iterator_t iterator) {
    (void)context;
    if (drain(iterator)) _exit(75); // parent starts a fresh device session
}

int main(int argc, const char *argv[]) {
    double interval = 0.5;
    uint32_t mask = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--preview") == 0) preview = true;
        else if (strcmp(argv[i], "--interval") == 0 && i + 1 < argc) interval = strtod(argv[++i], NULL);
        else if (strcmp(argv[i], "--patterns") == 0 && i + 1 < argc) {
            char *end = NULL;
            unsigned long bits = strtoul(argv[++i], &end, 10);
            if (!end || *end || bits > UINT32_MAX) return 64;
            mask = (uint32_t)bits;
        } else return 64;
    }
    signal(SIGPIPE, SIG_IGN);
    fcntl(STDOUT_FILENO, F_SETFL, fcntl(STDOUT_FILENO, F_GETFL) | O_NONBLOCK);
    parentPipe = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    if (!parentPipe) return 70;
    dispatch_source_set_event_handler(parentPipe, ^{
        char token;
        if (read(STDIN_FILENO, &token, sizeof(token)) <= 0) _exit(0);
    });
    dispatch_resume(parentPipe);

    IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
    if (!port) return 70;
    IONotificationPortSetDispatchQueue(port, dispatch_get_main_queue());
    if (IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("AppleMultitouchDevice"),
        topologyChanged, NULL, &arrivalIterator) != KERN_SUCCESS) return 70;
    drain(arrivalIterator);
    if (IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("AppleMultitouchDevice"),
        topologyChanged, NULL, &removalIterator) != KERN_SUCCESS) return 70;
    drain(removalIterator);

    void *library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LOCAL | RTLD_NOW);
    if (!library) return 69;
    CFArrayRef (*list)(void) = dlsym(library, "MTDeviceCreateList");
    io_service_t (*serviceFor)(const void *) = dlsym(library, "MTDeviceGetService");
    void (*registerFrame)(const void *, FrameCallback) = dlsym(library, "MTRegisterContactFrameCallback");
    int32_t (*start)(const void *, int32_t) = dlsym(library, "MTDeviceStart");
    if (!list || !serviceFor || !registerFrame || !start) return 69;
    retainedDevices = list();
    CFIndex count = retainedDevices ? CFArrayGetCount(retainedDevices) : 0;
    for (CFIndex i = 0; i < count && deviceCount < 16; i++) {
        const void *device = CFArrayGetValueAtIndex(retainedDevices, i);
        if (device && isTrackpad(serviceFor(device))) {
            PadRecognizer *r = pad_recognizer_create();
            pad_set_double_tap_interval(r, interval);
            pad_set_multifinger_mask(r, mask);
            devices[deviceCount++] = (Device){ .device = device, .recognizer = r, .requireFreshStart = !preview };
        }
    }
    for (size_t i = 0; i < deviceCount; i++) {
        registerFrame(devices[i].device, frameCallback);
        if (start(devices[i].device, 0) != 0) return 74;
    }
    const char *state = deviceCount ? "ready\n" : "waiting\n";
    emit(state, strlen(state));
    CFRunLoopRun();
    return 0;
}
