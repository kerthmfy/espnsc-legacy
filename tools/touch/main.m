// espntouch -- tap and swipe a jailbroken iOS 6 device from the shell.
//
// Written because the modern SimulateTouch CLI (/usr/bin/stouch, 2018 build)
// calls IOHIDEventSystemClientCreateWithType, which only exists from iOS 9, and
// dies with "Symbol not found" on 6.1.3. This links the iOS 6 names instead:
// IOHIDEventSystemClientCreate + IOHIDEventCreateDigitizerEvent, both present
// in IOKit since iOS 4.
//
// The two things that differ between iOS 6-era touch injectors are the
// transducer type and the numeric field used for isDisplayIntegrated, so both
// are arguments here and can be swept on the device:
//
//   espntouch tap x y [type] [field]
//
//   type   2 = finger, 3 = hand (default)
//   field  0 = do not set it, otherwise the IOHIDEvent field value to set to 1
//
// Build (Theos, path without spaces):
//   cd tools/touch && make THEOS=$HOME/theos
// Use:
//   scp espntouch root@device:/usr/bin/ && ssh root@device 'espntouch tap 264 440'
//
// Coordinates are in the device's screen space (640x960 pixels on a 4S).

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach_time.h>

typedef const void *IOHIDEventSystemClientRef;
typedef const void *IOHIDEventRef;

static IOHIDEventSystemClientRef (*pClientCreate)(CFAllocatorRef);
static IOHIDEventRef (*pCreateDigitizerEvent)(CFAllocatorRef, uint64_t, int,
                                              uint32_t, uint32_t, uint32_t, uint32_t,
                                              double, double, double, double, double,
                                              Boolean, Boolean, uint32_t);
static IOHIDEventRef (*pCreateFingerEvent)(CFAllocatorRef, uint64_t, int, uint32_t,
                                           double, double, double, double, double,
                                           Boolean, Boolean, uint32_t);
static void (*pDispatch)(IOHIDEventSystemClientRef, IOHIDEventRef);
static void (*pSetInteger)(IOHIDEventRef, uint32_t, int64_t);

static IOHIDEventSystemClientRef gClient = NULL;
static int     gType  = 3;          // kIOHIDDigitizerTransducerTypeHand
static uint32_t gField = 0xB0010;   // kIOHIDEventFieldDigitizerIsDisplayIntegrated

// Transducer types and masks from IOKit's IOHIDEventTypes.h (stable since iOS 4).
enum { kTransducerFinger = 2, kTransducerHand = 3 };
enum { kMaskRange = 1, kMaskTouch = 2, kMaskPosition = 4 };

static BOOL loadIOKit(void) {
    void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!h) { fprintf(stderr, "espntouch: cannot open IOKit: %s\n", dlerror()); return NO; }
    pClientCreate = dlsym(h, "IOHIDEventSystemClientCreate");
    pDispatch     = dlsym(h, "IOHIDEventSystemClientDispatchEvent");
    pCreateDigitizerEvent = dlsym(h, "IOHIDEventCreateDigitizerEvent");
    pCreateFingerEvent    = dlsym(h, "IOHIDEventCreateFingerEvent");
    pSetInteger   = dlsym(h, "IOHIDEventSetIntegerValue");
    if (!pClientCreate || !pDispatch || !pCreateDigitizerEvent) {
        fprintf(stderr, "espntouch: IOKit is missing the iOS 4-6 touch API\n");
        return NO;
    }
    gClient = (IOHIDEventSystemClientRef)pClientCreate(kCFAllocatorDefault);
    if (!gClient) { fprintf(stderr, "espntouch: no HID event system client\n"); return NO; }
    return YES;
}

// One transducer, at a point, down or up.
static void sendFinger(double x, double y, BOOL down) {
    uint32_t mask = kMaskPosition | (down ? (kMaskRange | kMaskTouch) : 0);
    IOHIDEventRef ev = NULL;
    if (gType == kTransducerFinger && pCreateFingerEvent) {
        ev = pCreateFingerEvent(kCFAllocatorDefault, mach_absolute_time(),
                                kTransducerFinger, 0, x, y, 0, 0, 0,
                                down ? 1 : 0, down ? 1 : 0, 0);
    } else {
        ev = pCreateDigitizerEvent(kCFAllocatorDefault, mach_absolute_time(),
                                   gType, 0, 0, mask, 0,
                                   x, y, 0, down ? 1 : 0, 0,
                                   down ? 1 : 0, down ? 1 : 0, 0);
    }
    if (!ev) return;
    if (gField != 0 && pSetInteger) pSetInteger(ev, gField, 1);
    pDispatch(gClient, ev);
    CFRelease(ev);
}

static void sleep_ms(double ms) {
    struct timespec ts;
    ts.tv_sec  = (time_t)(ms / 1000.0);
    ts.tv_nsec = (long)((ms - (ts.tv_sec * 1000.0)) * 1000000.0);
    nanosleep(&ts, NULL);
}

static int usage(void) {
    fprintf(stderr,
        "usage:\n"
        "  espntouch tap x y [type] [field]\n"
        "  espntouch swipe x1 y1 x2 y2 [ms] [steps] [type] [field]\n"
        "  espntouch down x y [type] [field] | up x y [type] [field]\n"
        "type: 2=finger 3=hand (default)  field: 0=unset, N=set field N to 1\n");
    return 2;
}

static void parseTypeField(int argc, char **argv, int base) {
    if (argc > base)     gType  = atoi(argv[base]);
    if (argc > base + 1) gField = (uint32_t)strtoul(argv[base + 1], NULL, 0);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) return usage();
        if (!loadIOKit()) return 1;

        NSString *cmd = [NSString stringWithUTF8String:argv[1]];
        if ([cmd isEqualToString:@"tap"] && argc >= 4) {
            parseTypeField(argc, argv, 4);
            double x = atof(argv[2]), y = atof(argv[3]);
            sendFinger(x, y, YES);
            sleep_ms(40);
            sendFinger(x, y, NO);
            printf("tap %.0f %.0f type=%d field=0x%x\n", x, y, gType, gField);
            return 0;
        }
        if ([cmd isEqualToString:@"down"] && argc >= 4) {
            parseTypeField(argc, argv, 4);
            sendFinger(atof(argv[2]), atof(argv[3]), YES);
            printf("down\n");
            return 0;
        }
        if ([cmd isEqualToString:@"up"] && argc >= 4) {
            parseTypeField(argc, argv, 4);
            sendFinger(atof(argv[2]), atof(argv[3]), NO);
            printf("up\n");
            return 0;
        }
        if ([cmd isEqualToString:@"swipe"] && argc >= 6) {
            double x1 = atof(argv[2]), y1 = atof(argv[3]);
            double x2 = atof(argv[4]), y2 = atof(argv[5]);
            double ms = (argc >= 7) ? atof(argv[6]) : 300.0;
            int steps = (argc >= 8) ? atoi(argv[7]) : 12;
            if (steps < 2) steps = 2;
            parseTypeField(argc, argv, 8);
            sendFinger(x1, y1, YES);
            for (int i = 1; i <= steps; i++) {
                double t = (double)i / (double)steps;
                sleep_ms(ms / steps);
                sendFinger(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, YES);
            }
            sendFinger(x2, y2, NO);
            printf("swipe %.0f,%.0f -> %.0f,%.0f in %.0fms\n", x1, y1, x2, y2, ms);
            return 0;
        }
        return usage();
    }
}
