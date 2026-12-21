// spacectl - minimal Spaces control for macOS 26/27 with SIP enabled.
//
// Uses SkyLight's bridged window-management operations (private perform entry
// points resolved from the dyld shared cache) instead of the Mission Control
// accessibility tree, which macOS 27 moved out of the Dock.
//
// Subcommands:
//   check                 report which APIs are usable (JSON, exit 3 if not)
//   spaces                list displays and their spaces (JSON)
//   windows [pid]         list normal windows, all or one process (JSON)
//   create-space [name]   create a user desktop, print its space id (JSON)
//   destroy-space <sid>   destroy the given space (JSON)
//   move <wid> <sid>      move one window to a space and verify it arrived
//   move-many <sid> <wid>... move a group in one operation
//   focus <sid>           make the space current without animation
//   dock-autohide [on|off] read or set the Dock's auto-hide (global setting)
//   panel-edge <wid> <x> <y> <w> <h> [wait <edge_x> <tol> <timeout_ms>]
//                         divider lines inside a window (JSON)
//   screen-allow [--check] [--target <id>]... [--path <abs-path>]...
//                         extend macOS's screen-capture approval cache so the
//                         periodic Screen Recording prompt stays quiet
//   version
//
// Exit codes: 0 ok, 1 failed, 2 bad usage, 3 unsupported on this macOS,
//             4 Full Disk Access is needed for screen-allow.

#import <AppKit/AppKit.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <math.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SPACECTL_VERSION "1.0.0"

#define SPACE_TYPE_USER 0
#define SPACE_TYPE_FULLSCREEN 4

static const char *kSkyLightPath =
    "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight";

static const char *kAsyncPerformSymbol =
    "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation";
static const char *kSyncPerformSymbol =
    "__ZL54_SLSPerformSynchronousBridgedWindowManagementOperationP46SLSSynchronousBridgedWindowManagementOperation";

// ---- SkyLight C API -------------------------------------------------------

typedef int SLSConnectionID;

static SLSConnectionID (*p_SLSMainConnectionID)(void);
static CFArrayRef (*p_SLSCopyManagedDisplaySpaces)(SLSConnectionID);
static int (*p_SLSSpaceGetType)(SLSConnectionID, uint64_t);
static CFArrayRef (*p_SLSCopySpacesForWindows)(SLSConnectionID, int, CFArrayRef);
static CFStringRef (*p_SLSCopyManagedDisplayForSpace)(SLSConnectionID, uint64_t);
static uint64_t (*p_SLSManagedDisplayGetCurrentSpace)(SLSConnectionID, CFStringRef);
static CGError (*p_SLSGetWindowOwner)(SLSConnectionID, uint32_t, int *);
static CGError (*p_SLSGetConnectionPSN)(SLSConnectionID, ProcessSerialNumber *);
static CGError (*p_SLSSpaceSetFrontPSN)(SLSConnectionID, uint64_t, ProcessSerialNumber);

typedef int64_t (*async_perform_fn)(id operation);
typedef id (*sync_perform_fn)(id operation);

static async_perform_fn p_asyncPerform;
static sync_perform_fn p_syncPerform;
static SLSConnectionID g_cid;

// HIServices' CoreDock calls apply instantly and persist like the System
// Settings toggle; `defaults write` would need a Dock restart instead.
static bool (*p_CoreDockGetAutoHideEnabled)(void);
static void (*p_CoreDockSetAutoHideEnabled)(bool);

static void fail(int code, const char *fmt, ...) __attribute__((noreturn, format(printf, 2, 3)));
static void fail(int code, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    fputs("spacectl: ", stderr);
    vfprintf(stderr, fmt, args);
    fputc('\n', stderr);
    va_end(args);
    exit(code);
}

// ---- symbol lookup --------------------------------------------------------

static struct mach_header_64 *find_image(const char *want, intptr_t *slide) {
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strcmp(name, want) == 0) {
            *slide = _dyld_get_image_vmaddr_slide(i);
            return (struct mach_header_64 *)_dyld_get_image_header(i);
        }
    }
    return NULL;
}

static void *find_private_symbol(const char *image, const char *symbol) {
    intptr_t slide = 0;
    struct mach_header_64 *hdr = find_image(image, &slide);
    if (!hdr) return NULL;

    struct segment_command_64 *linkedit = NULL;
    struct symtab_command *symtab = NULL;
    uint8_t *cursor = (uint8_t *)hdr + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        struct load_command *cmd = (struct load_command *)cursor;
        if (cmd->cmd == LC_SEGMENT_64) {
            struct segment_command_64 *seg = (struct segment_command_64 *)cmd;
            if (strncmp(seg->segname, SEG_LINKEDIT, sizeof(seg->segname)) == 0) linkedit = seg;
        } else if (cmd->cmd == LC_SYMTAB) {
            symtab = (struct symtab_command *)cmd;
        }
        cursor += cmd->cmdsize;
    }
    if (!linkedit || !symtab) return NULL;

    uint8_t *base = (uint8_t *)(linkedit->vmaddr - linkedit->fileoff + slide);
    const char *strings = (const char *)(base + symtab->stroff);
    struct nlist_64 *symbols = (struct nlist_64 *)(base + symtab->symoff);
    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        if (strcmp(strings + symbols[i].n_un.n_strx, symbol) == 0) {
            return (void *)(symbols[i].n_value + slide);
        }
    }
    return NULL;
}

static bool load_skylight(void) {
    void *handle = dlopen(kSkyLightPath, RTLD_NOW);
    if (!handle) return false;

#define RESOLVE(field, name) \
    do { *(void **)(&field) = dlsym(handle, name); } while (0)
    RESOLVE(p_SLSMainConnectionID, "SLSMainConnectionID");
    RESOLVE(p_SLSCopyManagedDisplaySpaces, "SLSCopyManagedDisplaySpaces");
    RESOLVE(p_SLSSpaceGetType, "SLSSpaceGetType");
    RESOLVE(p_SLSCopySpacesForWindows, "SLSCopySpacesForWindows");
    RESOLVE(p_SLSCopyManagedDisplayForSpace, "SLSCopyManagedDisplayForSpace");
    RESOLVE(p_SLSManagedDisplayGetCurrentSpace, "SLSManagedDisplayGetCurrentSpace");
    RESOLVE(p_SLSGetWindowOwner, "SLSGetWindowOwner");
    RESOLVE(p_SLSGetConnectionPSN, "SLSGetConnectionPSN");
    RESOLVE(p_SLSSpaceSetFrontPSN, "SLSSpaceSetFrontPSN");
#undef RESOLVE

    p_asyncPerform = (async_perform_fn)find_private_symbol(kSkyLightPath, kAsyncPerformSymbol);
    p_syncPerform = (sync_perform_fn)find_private_symbol(kSkyLightPath, kSyncPerformSymbol);

    void *as = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW);
    if (as) {
        *(void **)(&p_CoreDockGetAutoHideEnabled) = dlsym(as, "CoreDockGetAutoHideEnabled");
        *(void **)(&p_CoreDockSetAutoHideEnabled) = dlsym(as, "CoreDockSetAutoHideEnabled");
    }

    g_cid = p_SLSMainConnectionID ? p_SLSMainConnectionID() : 0;
    return p_SLSMainConnectionID && p_SLSCopyManagedDisplaySpaces && p_SLSSpaceGetType;
}

// ---- operation helpers ----------------------------------------------------

// All operation inits are called with a typed objc_msgSend; NSInvocation does
// not survive the private ARC calling conventions in these classes.

static id op_create(NSDictionary *options, NSDictionary *values) {
    Class cls = objc_getClass("SLSBridgedSpaceCreateOperation");
    if (!cls) return nil;
    id obj = ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(alloc));
    return ((id (*)(id, SEL, id, id))objc_msgSend)(obj, @selector(initWithOptions:values:), options, values);
}

static id op_destroy(uint64_t sid) {
    Class cls = objc_getClass("SLSBridgedSpaceDestroyOperation");
    if (!cls) return nil;
    id obj = ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(alloc));
    return ((id (*)(id, SEL, uint64_t))objc_msgSend)(obj, @selector(initWithSpaceID:), sid);
}

static id op_set_name(uint64_t sid, NSString *name) {
    Class cls = objc_getClass("SLSBridgedSpaceSetNameOperation");
    if (!cls) return nil;
    id obj = ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(alloc));
    return ((id (*)(id, SEL, uint64_t, id))objc_msgSend)(obj, @selector(initWithSpaceID:name:), sid, name);
}

static id op_move(NSArray *windows, uint64_t sid) {
    Class cls = objc_getClass("SLSBridgedMoveWindowsToManagedSpaceOperation");
    if (!cls) return nil;
    id obj = ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(alloc));
    return ((id (*)(id, SEL, id, uint64_t))objc_msgSend)(obj, @selector(initWithWindows:spaceID:), windows, sid);
}

static id op_set_current_space(NSString *display, uint64_t sid) {
    Class cls = objc_getClass("SLSBridgedManagedDisplaySetCurrentSpaceOperation");
    if (!cls) return nil;
    id obj = ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(alloc));
    return ((id (*)(id, SEL, id, uint64_t))objc_msgSend)(
        obj, @selector(initWithDisplayIdentifier:spaceID:), display, sid);
}

// ---- space queries --------------------------------------------------------

static uint64_t cf_dict_u64(CFDictionaryRef dict, CFStringRef key) {
    uint64_t result = 0;
    CFTypeRef value = CFDictionaryGetValue(dict, key);
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) {
        CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, &result);
    }
    return result;
}

static int space_type(uint64_t sid) {
    return p_SLSSpaceGetType ? p_SLSSpaceGetType(g_cid, sid) : -1;
}

static CFArrayRef displays_snapshot(void) {
    return p_SLSCopyManagedDisplaySpaces(g_cid);
}

// Retained display uuid that owns the given space, or NULL.
static CFStringRef display_for_space(uint64_t sid) {
    CFArrayRef displays = displays_snapshot();
    if (!displays) return NULL;
    CFStringRef found = NULL;
    for (CFIndex i = 0; i < CFArrayGetCount(displays) && !found; i++) {
        CFDictionaryRef display = CFArrayGetValueAtIndex(displays, i);
        CFArrayRef spaces = CFDictionaryGetValue(display, CFSTR("Spaces"));
        if (!spaces) continue;
        for (CFIndex j = 0; j < CFArrayGetCount(spaces); j++) {
            if (cf_dict_u64(CFArrayGetValueAtIndex(spaces, j), CFSTR("id64")) == sid) {
                CFStringRef uuid = CFDictionaryGetValue(display, CFSTR("Display Identifier"));
                if (uuid) found = CFRetain(uuid);
                break;
            }
        }
    }
    CFRelease(displays);
    return found;
}

static bool space_exists(uint64_t sid) {
    CFStringRef display = display_for_space(sid);
    if (display) CFRelease(display);
    return display != NULL;
}

static int window_spaces(uint32_t wid, uint64_t *out, int max) {
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberSInt32Type, &wid);
    CFArrayRef windows = CFArrayCreate(NULL, (const void **)&number, 1, &kCFTypeArrayCallBacks);
    CFRelease(number);
    CFArrayRef spaces = p_SLSCopySpacesForWindows(g_cid, 0x7, windows);
    CFRelease(windows);
    if (!spaces) return 0;
    int n = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(spaces) && n < max; i++) {
        uint64_t sid = 0;
        CFTypeRef value = CFArrayGetValueAtIndex(spaces, i);
        if (value && CFGetTypeID(value) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, &sid);
        }
        out[n++] = sid;
    }
    CFRelease(spaces);
    return n;
}

static bool window_on_space(uint32_t wid, uint64_t sid) {
    uint64_t spaces[16];
    int n = window_spaces(wid, spaces, 16);
    for (int i = 0; i < n; i++) {
        if (spaces[i] == sid) return true;
    }
    return false;
}

static double now_ms(void) {
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static void pause_ms(double ms) {
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, ms / 1000.0, true);
}

// ---- commands -------------------------------------------------------------

static int cmd_check(void) {
    bool core = p_SLSMainConnectionID && p_SLSCopyManagedDisplaySpaces && p_SLSSpaceGetType;
    bool create = p_syncPerform && objc_getClass("SLSBridgedSpaceCreateOperation") &&
                  objc_getClass("SLSBridgedSpaceSetNameOperation");
    bool move = p_asyncPerform && objc_getClass("SLSBridgedMoveWindowsToManagedSpaceOperation") &&
                objc_getClass("SLSBridgedManagedDisplaySetCurrentSpaceOperation") &&
                objc_getClass("SLSBridgedSpaceDestroyOperation");
    NSOperatingSystemVersion v = [[NSProcessInfo processInfo] operatingSystemVersion];
    printf("{\"version\":\"%s\",\"macos\":\"%ld.%ld.%ld\",\"core\":%s,\"space\":%s,\"move\":%s}\n",
           SPACECTL_VERSION, (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion,
           core ? "true" : "false", create ? "true" : "false", move ? "true" : "false");
    return (core && create && move) ? 0 : 3;
}

static int cmd_spaces(void) {
    CFArrayRef displays = displays_snapshot();
    if (!displays) fail(1, "could not read spaces");

    printf("[");
    for (CFIndex i = 0; i < CFArrayGetCount(displays); i++) {
        CFDictionaryRef display = CFArrayGetValueAtIndex(displays, i);
        CFStringRef uuid = CFDictionaryGetValue(display, CFSTR("Display Identifier"));
        char ubuf[128] = {0};
        if (uuid) CFStringGetCString(uuid, ubuf, sizeof(ubuf), kCFStringEncodingUTF8);
        uint64_t current = uuid ? p_SLSManagedDisplayGetCurrentSpace(g_cid, uuid) : 0;
        printf("%s{\"display\":\"%s\",\"current\":%llu,\"spaces\":[", i ? "," : "", ubuf,
               (unsigned long long)current);
        CFArrayRef spaces = CFDictionaryGetValue(display, CFSTR("Spaces"));
        CFIndex count = spaces ? CFArrayGetCount(spaces) : 0;
        for (CFIndex j = 0; j < count; j++) {
            uint64_t sid = cf_dict_u64(CFArrayGetValueAtIndex(spaces, j), CFSTR("id64"));
            printf("%s{\"id\":%llu,\"type\":%d}", j ? "," : "", (unsigned long long)sid, space_type(sid));
        }
        printf("]}");
    }
    printf("]\n");
    CFRelease(displays);
    return 0;
}

static int cmd_windows(pid_t filter_pid) {
    CFArrayRef list = CGWindowListCopyWindowInfo(
        kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!list) fail(1, "could not read window list");

    printf("[");
    int printed = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        CFDictionaryRef info = CFArrayGetValueAtIndex(list, i);
        CFNumberRef owner_ref = CFDictionaryGetValue(info, kCGWindowOwnerPID);
        CFNumberRef layer_ref = CFDictionaryGetValue(info, kCGWindowLayer);
        CFNumberRef wid_ref = CFDictionaryGetValue(info, kCGWindowNumber);
        if (!owner_ref || !layer_ref || !wid_ref) continue;

        int owner = 0, layer = -1;
        uint32_t wid = 0;
        CFNumberGetValue(owner_ref, kCFNumberIntType, &owner);
        CFNumberGetValue(layer_ref, kCFNumberIntType, &layer);
        CFNumberGetValue(wid_ref, kCFNumberSInt32Type, &wid);
        if ((filter_pid && owner != filter_pid) || layer != 0 || !wid) continue;

        CGRect bounds = CGRectZero;
        CFDictionaryRef bounds_ref = CFDictionaryGetValue(info, kCGWindowBounds);
        if (!bounds_ref || !CGRectMakeWithDictionaryRepresentation(bounds_ref, &bounds)) continue;
        if (bounds.size.width < 100 || bounds.size.height < 100) continue;

        uint64_t spaces[16];
        int n = window_spaces(wid, spaces, 16);
        if (n == 0) continue;

        char obuf[256] = {0};
        CFStringRef owner_name = CFDictionaryGetValue(info, kCGWindowOwnerName);
        if (owner_name) CFStringGetCString(owner_name, obuf, sizeof(obuf), kCFStringEncodingUTF8);

        printf("%s{\"id\":%u,\"pid\":%d,\"app\":\"", printed++ ? "," : "", wid, owner);
        for (char *p = obuf; *p; p++) {
            if (*p == '"' || *p == '\\') putchar('\\');
            if ((unsigned char)*p < 0x20) continue;
            putchar(*p);
        }
        printf("\",\"spaces\":[");
        for (int s = 0; s < n; s++) printf("%s%llu", s ? "," : "", (unsigned long long)spaces[s]);
        printf("],\"fullscreen\":%s,\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d}",
               space_type(spaces[0]) == SPACE_TYPE_FULLSCREEN ? "true" : "false",
               (int)bounds.origin.x, (int)bounds.origin.y, (int)bounds.size.width, (int)bounds.size.height);
    }
    printf("]\n");
    CFRelease(list);
    return 0;
}

static int cmd_create_space(const char *name) {
    if (!p_syncPerform) fail(3, "bridged space operations unavailable on this macOS");

    uint64_t before[64];
    int known = 0;
    CFArrayRef displays = displays_snapshot();
    if (displays) {
        for (CFIndex i = 0; i < CFArrayGetCount(displays); i++) {
            CFArrayRef spaces = CFDictionaryGetValue(CFArrayGetValueAtIndex(displays, i), CFSTR("Spaces"));
            if (!spaces) continue;
            for (CFIndex j = 0; j < CFArrayGetCount(spaces) && known < 64; j++) {
                before[known++] = cf_dict_u64(CFArrayGetValueAtIndex(spaces, j), CFSTR("id64"));
            }
        }
        CFRelease(displays);
    }

    id op = op_create(@{}, @{});
    if (!op) fail(1, "could not build create operation");
    id result = p_syncPerform(op);

    uint64_t new_sid = 0;
    if (result && [result respondsToSelector:@selector(spaceID)]) {
        new_sid = ((uint64_t (*)(id, SEL))objc_msgSend)(result, @selector(spaceID));
    }
    if (!new_sid) {
        double deadline = now_ms() + 1500;
        while (!new_sid && now_ms() < deadline) {
            CFArrayRef now = displays_snapshot();
            if (now) {
                for (CFIndex i = 0; i < CFArrayGetCount(now); i++) {
                    CFArrayRef spaces = CFDictionaryGetValue(CFArrayGetValueAtIndex(now, i), CFSTR("Spaces"));
                    if (!spaces) continue;
                    for (CFIndex j = 0; j < CFArrayGetCount(spaces); j++) {
                        uint64_t sid = cf_dict_u64(CFArrayGetValueAtIndex(spaces, j), CFSTR("id64"));
                        bool seen = false;
                        for (int k = 0; k < known; k++) if (before[k] == sid) { seen = true; break; }
                        if (!seen) new_sid = sid;
                    }
                }
                CFRelease(now);
            }
            if (!new_sid) pause_ms(50);
        }
    }
    if (!new_sid) fail(1, "space was not created");

    if (name && name[0]) {
        id rename = op_set_name(new_sid, @(name));
        if (rename) p_asyncPerform(rename);
    }
    printf("{\"created\":true,\"space\":%llu}\n", (unsigned long long)new_sid);
    return 0;
}

static int cmd_destroy_space(uint64_t sid) {
    if (!p_asyncPerform) fail(3, "bridged space operations unavailable on this macOS");
    if (!space_exists(sid)) fail(1, "space %llu does not exist", (unsigned long long)sid);

    CFStringRef display = display_for_space(sid);
    if (display) {
        uint64_t current = p_SLSManagedDisplayGetCurrentSpace(g_cid, display);
        CFRelease(display);
        if (current == sid) fail(1, "refusing to destroy the active space %llu", (unsigned long long)sid);
    }

    id op = op_destroy(sid);
    if (!op) fail(1, "could not build destroy operation");
    p_asyncPerform(op);

    double deadline = now_ms() + 2000;
    while (space_exists(sid) && now_ms() < deadline) pause_ms(20);
    if (space_exists(sid)) fail(1, "space %llu still exists", (unsigned long long)sid);
    printf("{\"destroyed\":true,\"space\":%llu}\n", (unsigned long long)sid);
    return 0;
}

static int cmd_move(NSArray<NSNumber *> *ids, uint64_t sid, int timeout_ms) {
    if (!p_asyncPerform) fail(3, "bridged move operation unavailable on this macOS");
    if (!space_exists(sid)) fail(1, "space %llu does not exist", (unsigned long long)sid);
    if (space_type(sid) == SPACE_TYPE_FULLSCREEN) {
        fail(2, "space %llu is a fullscreen space", (unsigned long long)sid);
    }
    NSMutableArray<NSNumber *> *windows = [NSMutableArray array];
    for (NSNumber *num in ids) {
        if (!window_on_space(num.unsignedIntValue, sid)) [windows addObject:num];
    }
    double start = now_ms();
    if (windows.count) {
        int owner_cid = 0;
        ProcessSerialNumber psn = {0};
        bool have_psn = p_SLSGetWindowOwner(g_cid, windows.lastObject.unsignedIntValue, &owner_cid) == kCGErrorSuccess &&
                        p_SLSGetConnectionPSN(owner_cid, &psn) == kCGErrorSuccess;
        id op = op_move(windows, sid);
        if (!op) fail(1, "could not build move operation");
        p_asyncPerform(op);
        if (have_psn) p_SLSSpaceSetFrontPSN(g_cid, sid, psn);

        // All members share one deadline. A partial move must trigger recovery.
        for (NSNumber *num in windows) {
            while (!window_on_space(num.unsignedIntValue, sid)) {
                if (now_ms() - start >= timeout_ms) {
                    fail(1, "window %u did not reach space %llu within %d ms",
                         num.unsignedIntValue, (unsigned long long)sid, timeout_ms);
                }
                pause_ms(2);
            }
        }
    }
    if (ids.count == 1) printf("{\"moved\":true,\"window\":%u,", ids.firstObject.unsignedIntValue);
    else printf("{\"moved\":true,\"count\":%lu,", (unsigned long)ids.count);
    printf("\"space\":%llu,\"ms\":%.1f}\n", (unsigned long long)sid, now_ms() - start);
    return 0;
}

static int cmd_focus(uint64_t sid) {
    if (!p_asyncPerform) fail(3, "bridged display operation unavailable on this macOS");
    CFStringRef display = display_for_space(sid);
    if (!display) fail(1, "space %llu not found", (unsigned long long)sid);
    uint64_t current = p_SLSManagedDisplayGetCurrentSpace(g_cid, display);
    if (current == sid) {
        CFRelease(display);
        printf("{\"focused\":true,\"space\":%llu,\"ms\":0}\n", (unsigned long long)sid);
        return 0;
    }

    double start = now_ms();
    id op = op_set_current_space((__bridge NSString *)display, sid);
    if (!op) { CFRelease(display); fail(1, "could not build focus operation"); }
    p_asyncPerform(op);

    bool done = false;
    while (!(done = p_SLSManagedDisplayGetCurrentSpace(g_cid, display) == sid) &&
           now_ms() - start < 2000) {
        pause_ms(5);
    }
    CFRelease(display);
    if (!done) fail(1, "space %llu did not become current", (unsigned long long)sid);
    printf("{\"focused\":true,\"space\":%llu,\"ms\":%.1f}\n", (unsigned long long)sid, now_ms() - start);
    return 0;
}

static int cmd_dock_autohide(const char *want) {
    if (!p_CoreDockGetAutoHideEnabled || !p_CoreDockSetAutoHideEnabled) {
        fail(3, "CoreDock auto-hide API unavailable on this macOS");
    }
    if (want) {
        bool on;
        if (strcmp(want, "on") == 0) on = true;
        else if (strcmp(want, "off") == 0) on = false;
        else fail(2, "expected on or off, got '%s'", want);
        if (p_CoreDockGetAutoHideEnabled() != on) p_CoreDockSetAutoHideEnabled(on);
    }
    printf("{\"autohide\":%s}\n", p_CoreDockGetAutoHideEnabled() ? "true" : "false");
    return 0;
}

// Divider lines inside a window, found from the window's own picture: every
// sash is a 1 px line a few shades brighter than the background on either
// side. Option+X uses them to keep the Agent chat box's share of the window.
// The snapshot entry point is looked up at runtime: the SDK marks it
// unavailable since macOS 15, but it is still there.
//   panel-edge <wid> <x> <y> <width> <height> [wait <from_x> <to_x> <tol> <timeout_ms>]
// The rectangle is the window frame in screen points. With `wait` the picture
// is retaken until no line sits at from_x any more and one sits at to_x (both
// in points from the window's left edge, give or take tol), or the timeout
// passes: that is how the caller knows a new zoom level has been drawn and can
// act on the layout it produced. A negative to_x drops the second condition,
// for a caller that knows where the line was but not where it is going.
// The chat box's input row is reported as well: it is the one wide, slightly
// brighter band at the very bottom of the window, and it is what tells the
// chat box from the editor, which has the same background and sits next to
// the chat list in the usual layout. Waiting polls on the bottom third of the
// window, which holds both the sashes and that input row.

#define PANEL_MAX_EDGES 32

typedef struct {
    double x;     // points from the window's left edge
    double l;     // background brightness left of the line
    double r;     // background brightness right of the line
    double span;  // share of the picture's height the line is drawn on
} panel_edge;

typedef struct {
    double x;  // points from the window's left edge
    double w;  // width in points
} panel_band;

typedef CGImageRef (*snapshot_fn)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);

// 10th percentile brightness of every column between two rows: the background
// of that strip, with the text ignored.
static void panel_profile(const uint8_t *buf, size_t w, size_t y0, size_t y1,
                          double *out) {
    if (y1 <= y0) y1 = y0 + 1;
    int step = y1 - y0 > 400 ? 2 : 1;
    for (size_t c = 0; c < w; c++) {
        int hist[256] = {0}, n = 0;
        for (size_t y = y0; y < y1; y += step) {
            const uint8_t *p = buf + y * w * 4 + c * 4;
            hist[(p[0] * 299 + p[1] * 587 + p[2] * 114) / 1000]++;
            n++;
        }
        int want = n / 10 + 1, acc = 0, v = 0;
        for (int i = 0; i < 256; i++) {
            acc += hist[i];
            if (acc >= want) { v = i; break; }
        }
        out[c] = v;
    }
}

// The chat box's input row: a strip near the bottom of the window that is
// brighter than the panel background above it. Both the row's height and its
// distance from the bottom move with the zoom level and with how much has been
// typed, so the strip is scanned rather than fixed, and the widest run that no
// divider runs through wins: a background change that spans a sash belongs to
// the panel, not to the box. The composer sits in the chat box, the panel
// immediately left of the chat list on the window's right edge: a row in any
// other panel (a video preview, a terminal, a picture in the editor) is not a
// composer even when it looks like one, and dragging the divider beside it
// would widen the wrong panel. The composer also keeps a margin to the dividers
// on either side of it, which is what tells it from a panel that fills its
// own, such as a terminal. `bottom` is the height of the picture in points,
// i.e. how far up from the window's bottom edge the picture reaches.
static void panel_input(const uint8_t *buf, size_t w, size_t h, double scale,
                        double bottom, const panel_edge *edges, int count,
                        panel_band *input) {
    input->x = -1;
    input->w = 0;
    double chat_right = -1;
    for (int i = 0; i < count; i++) {
        if (edges[i].span >= 0.6 && edges[i].x > chat_right) chat_right = edges[i].x;
    }
    double *ref = calloc(w, sizeof(double));
    double *row = calloc(w, sizeof(double));
    if (!ref || !row) fail(1, "out of memory for the input row");
    size_t r0 = (size_t)fmax(0, fmin((double)h, (bottom - 260) * scale));
    size_t r1 = (size_t)fmax(0, fmin((double)h, (bottom - 110) * scale));
    panel_profile(buf, w, r0, r1, ref);
    for (double top = 150; top >= 18; top -= 6) {
        size_t y0 = (size_t)fmax(0, fmin((double)h, (bottom - top) * scale));
        size_t y1 = (size_t)fmax(0, fmin((double)h, (bottom - top + 24) * scale));
        if (y1 - y0 < 8) continue;
        panel_profile(buf, w, y0, y1, row);
        long first = -1;
        for (long c = 0; c <= (long)w; c++) {
            bool lit = c < (long)w && c >= (long)(30 * scale) && row[c] - ref[c] >= 4;
            if (lit) {
                if (first < 0) first = c;
                continue;
            }
            if (first < 0) continue;
            double x0 = (double)first / scale, x1 = (double)c / scale;
            bool crossed = false, flush = false, framed = false;
            double left = -1, right = -1;
            for (int i = 0; i < count; i++) {
                // Only a line that runs the whole height is a divider. The
                // border a focused composer draws around itself is a line too,
                // and it sits exactly on the edges of the run: reading it as a
                // divider made the composer look like a panel that fills its
                // own area, and the box was then never found.
                if (edges[i].span < 0.6) {
                    if (fabs(edges[i].x - x0) <= 2 || fabs(edges[i].x - x1) <= 2) framed = true;
                    continue;
                }
                if (edges[i].x > x0 + 2 && edges[i].x < x1 - 2) crossed = true;
                if (edges[i].x <= x0 + 2 && (left < 0 || edges[i].x > left)) left = edges[i].x;
                if (edges[i].x >= x1 - 2 && (right < 0 || edges[i].x < right)) right = edges[i].x;
            }
            if (left >= 0 && x0 - left < 5) flush = true;
            if (right >= 0 && right - x1 < 5) flush = true;
            bool in_chat = right >= 0 && fabs(right - chat_right) <= 0.5;
            if (in_chat && !crossed && (!flush || framed) && x1 - x0 >= 30 && x1 - x0 > input->w) {
                input->x = x0;
                input->w = x1 - x0;
            }
            first = -1;
        }
    }
    free(ref);
    free(row);
}

// Number of lines found, or -1 when the window cannot be captured. A `band`
// capture takes the bottom of the window: normally the bottom third, but at
// least 180 points tall when the window is short (small screens and short
// tiles), which keeps enough context for the input-row scan. The sashes run
// the whole height, and a band costs far fewer pixels than the full window,
// which matters when the caller is waiting for a redraw. The input row is only
// looked for in a picture that holds the bottom of the window, which both kinds
// do, and only when the caller asks for it: a poll that is watching for a line
// to move has no use for it and is that much quicker without the scan.
static int panel_snapshot(snapshot_fn p_snapshot, CGWindowID wid, CGRect rect,
                          bool band, bool want_input, panel_edge *edges,
                          panel_band *input, double *scale_out) {
    double band_h = fmax(rect.size.height * 0.30, 180.0);
    if (band_h > rect.size.height) band_h = rect.size.height;
    CGRect grab = band ? CGRectMake(rect.origin.x, rect.origin.y + rect.size.height - band_h,
                                    rect.size.width, band_h)
                       : rect;
    CGImageRef img = p_snapshot(grab, kCGWindowListOptionIncludingWindow, wid,
                                kCGWindowImageBoundsIgnoreFraming);
    if (!img) return -1;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    double scale = (double)w / rect.size.width;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    uint8_t *buf = calloc(w * h * 4, 1);
    CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, w * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!buf || !ctx) fail(1, "out of memory for window %u", (unsigned)wid);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    CGImageRelease(img);

    // 10th percentile brightness per column over the window body: the
    // background, ignoring text. The title bar and status bar are left out so
    // they cannot flatten the profile; in a band picture the status bar is a
    // seventh of the rows, which is more than the percentile leaves room for,
    // so it is cut by its own height rather than by a share of the window.
    double *bg = calloc(w, sizeof(double));
    if (!bg) fail(1, "out of memory for window %u", (unsigned)wid);
    size_t y0 = band ? 0 : (size_t)(h * 0.12);
    size_t y1 = band ? (size_t)fmax(1, (double)h - 30 * scale) : (size_t)(h * 0.97);
    panel_profile(buf, w, y0, y1, bg);

    // A line is a column brighter than the four columns on either side; a
    // sash two device pixels wide is one line, so neighbours are grouped.
    int count = 0;
    long first = -1, last = -1;
    for (long c = 4; c <= (long)w - 4; c++) {
        bool line = false;
        if (c < (long)w - 4) {
            double l = 0, r = 0;
            for (long k = c - 4; k < c; k++) l += bg[k];
            for (long k = c + 1; k < c + 5; k++) r += bg[k];
            line = bg[c] - l / 4 >= 3.5 && bg[c] - r / 4 >= 3.5;
        }
        if (line) {
            if (first < 0) first = c;
            last = c;
            continue;
        }
        if (first < 0 || c - last <= 3) continue;
        if (count < PANEL_MAX_EDGES) {
            double l = 0, r = 0;
            for (long k = first - 4; k < first; k++) l += bg[k];
            for (long k = last + 1; k < last + 5; k++) r += bg[k];
            // How much of the body the line is really drawn on. A sash runs the
            // whole height; the border around a focused composer covers only the
            // composer's own rows, and the percentile profile still picks it up.
            double line = 0;
            for (long k = first; k <= last; k++) line += bg[k];
            line /= (double)(last - first + 1);
            long on = 0, rows = 0;
            for (size_t y = y0; y < y1; y++) {
                const uint8_t *p = buf + y * w * 4 + first * 4;
                double b = 0;
                for (long k = first; k <= last; k++, p += 4) {
                    b += (p[0] * 299 + p[1] * 587 + p[2] * 114) / 1000.0;
                }
                b /= (double)(last - first + 1);
                rows++;
                if (b >= line - 3) on++;
            }
            edges[count].x = (double)(first + last) / 2 / scale;
            edges[count].l = l / 4;
            edges[count].r = r / 4;
            edges[count].span = rows > 0 ? (double)on / (double)rows : 0;
            count++;
        }
        first = last = -1;
    }
    free(bg);
    if (want_input) {
        // The input row is read against the lines just found: a run a divider
        // passes through is a panel background, not the chat box's composer.
        panel_input(buf, w, h, scale, rect.origin.y + rect.size.height - grab.origin.y,
                    edges, count, input);
    } else {
        input->x = -1;
        input->w = 0;
    }
    free(buf);
    *scale_out = scale;
    return count;
}

static int cmd_panel_edge(int argc, char **argv) {
    static snapshot_fn p_snapshot;
    static bool looked_up;
    if (!looked_up) {
        looked_up = true;
        p_snapshot = (snapshot_fn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    }
    if (!p_snapshot) fail(3, "CGWindowListCreateImage unavailable on this macOS");
    char *end = NULL;
    unsigned long long wid = strtoull(argv[2], &end, 10);
    if (!end || *end != '\0' || wid == 0 || wid > UINT32_MAX) fail(2, "invalid window id '%s'", argv[2]);
    double wx = atof(argv[3]), wy = atof(argv[4]);
    double ww = atof(argv[5]), wh = atof(argv[6]);
    if (ww < 200 || wh < 120) fail(2, "window too small");

    bool waiting = false, hit = false, band = false;
    double from_x = 0, to_x = 0, tol = 0, timeout = 0;
    if (argc == 12 && strcmp(argv[7], "wait") == 0) {
        waiting = true;
        band = true;
        from_x = atof(argv[8]);
        to_x = atof(argv[9]);
        tol = atof(argv[10]);
        timeout = atof(argv[11]);
        if (tol <= 0) tol = 12;
        if (timeout <= 0 || timeout > 5000) timeout = 600;
    } else if (argc == 8 && strcmp(argv[7], "band") == 0) {
        // A plain reading of the bottom band only: the sashes run the whole
        // height and the input row sits at the bottom, so the band holds
        // everything a reading needs and costs a third of the pixels.
        band = true;
    } else if (argc != 7) {
        fail(2, "usage: panel-edge <wid> <x> <y> <w> <h> [band | wait <from_x> <to_x> <tol> <timeout_ms>]");
    }

    double start = now_ms();
    panel_edge edges[PANEL_MAX_EDGES];
    panel_band input = {-1, 0};
    double scale = 1;
    int count = -1;
    CGRect rect = CGRectMake(wx, wy, ww, wh);
    if (waiting) {
        // Polling watches for a line to move and nothing else, so the input
        // row is left out of every poll; the picture that ends the wait is
        // read once more with it.
        for (;;) {
            count = panel_snapshot(p_snapshot, (CGWindowID)wid, rect, true, false,
                                   edges, &input, &scale);
            if (count < 0) fail(1, "cannot snapshot window %llu", wid);
            bool gone = true, arrived = false;
            for (int i = 0; i < count; i++) {
                if (fabs(edges[i].x - from_x) <= tol) gone = false;
                if (fabs(edges[i].x - to_x) <= tol) arrived = true;
            }
            // A negative to_x means the caller only knows where the line was.
            hit = gone && (to_x < 0 || arrived);
            if (hit || now_ms() - start >= timeout) break;
            usleep(8000);
        }
        // The picture that ends the wait is read once more with the input row,
        // on the band like every other reading: a wait that ran out is already
        // the slow path, and a whole-window picture on top of it is what made
        // the caller time out and throw the reading away.
        count = panel_snapshot(p_snapshot, (CGWindowID)wid, rect, true, true, edges,
                               &input, &scale);
        if (count < 0) fail(1, "cannot snapshot window %llu", wid);
    } else {
        count = panel_snapshot(p_snapshot, (CGWindowID)wid, rect, band, true, edges,
                               &input, &scale);
        if (count < 0) fail(1, "cannot snapshot window %llu", wid);
        hit = true;
    }

    printf("{\"width\":%.1f,\"scale\":%.1f,\"hit\":%s,\"ms\":%.1f,\"edges\":[",
           ww, scale, hit ? "true" : "false", now_ms() - start);
    for (int i = 0; i < count; i++) {
        printf("%s{\"x\":%.1f,\"l\":%.1f,\"r\":%.1f,\"span\":%.2f}", i ? "," : "",
               edges[i].x, edges[i].l, edges[i].r, edges[i].span);
    }
    if (input.x >= 0) printf("],\"input\":{\"x\":%.1f,\"w\":%.1f}}", input.x, input.w);
    else puts("],\"input\":null}");
    return 0;
}

// ---- screen recording approval cache --------------------------------------
//
// macOS 15.1+ records per-app Screen Recording approvals in replayd's group
// container. There is no "always allow" policy (didPresentScreenCapturePrivacyHint
// only understands 30 and 90 day intervals); the periodic prompt is driven by
// the age of kScreenCaptureApprovalLastUsed / kScreenCapturePrivacyHintDate.
// Pushing those dates far into the future keeps the prompt away, and tile4x
// refreshes them daily because replayd rewrites LastUsed after each capture.

static const char *kScreenApprovalsPath =
    "Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist";
static const long kScreenApprovalPolicy = 7776000;  // 90 days

static id screen_display_value(id value) {
    if ([value isKindOfClass:[NSDate class]]) {
        NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
        return [formatter stringFromDate:(NSDate *)value];
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (id key in (NSDictionary *)value) {
            out[[key description]] = screen_display_value(((NSDictionary *)value)[key]);
        }
        return out;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id item in (NSArray *)value) [out addObject:screen_display_value(item)];
        return out;
    }
    if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]]) {
        return value;
    }
    return [value description] ?: @"";
}

static void print_screen_json(NSDictionary *report) {
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:report
                                                  options:NSJSONWritingSortedKeys
                                                    error:&error];
    if (!json) fail(1, "cannot encode JSON report: %s", error.localizedDescription.UTF8String);
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
}

static bool screen_key_is_ours(NSString *key) {
    NSString *lower = key.lowercaseString;
    return [lower containsString:@"hammerspoon"] ||
           [lower containsString:@"tile4x"] ||
           [lower containsString:@"spacectl"];
}

static int cmd_screen_allow(int argc, char **argv) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *targets = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    void (^add_target)(NSString *) = ^(NSString *target) {
        if (target.length > 0 && ![seen containsObject:target]) {
            [seen addObject:target];
            [targets addObject:target];
        }
    };
    void (^add_path)(NSString *) = ^(NSString *path) {
        add_target(path);
        BOOL is_dir = NO;
        [fm fileExistsAtPath:path isDirectory:&is_dir];
        NSString *url = [NSURL fileURLWithPath:path isDirectory:is_dir].absoluteString;
        add_target(url);
        if (is_dir && ![url hasSuffix:@"/"]) add_target([url stringByAppendingString:@"/"]);
    };

    add_target(@"org.hammerspoon.Hammerspoon");
    add_path(@"/Applications/Hammerspoon.app");

    char exe[PATH_MAX];
    uint32_t exe_size = sizeof(exe);
    if (_NSGetExecutablePath(exe, &exe_size) == 0) {
        NSString *raw_path = [NSString stringWithUTF8String:exe];
        if (raw_path) add_path(raw_path);
        char resolved[PATH_MAX];
        const char *real = realpath(exe, resolved);
        NSString *exe_path = [NSString stringWithUTF8String:real ? resolved : exe];
        if (exe_path) add_path(exe_path);
    }

    bool check_only = false;
    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--check") == 0) {
            check_only = true;
        } else if (strcmp(argv[i], "--target") == 0 && i + 1 < argc) {
            NSString *target = [NSString stringWithUTF8String:argv[++i]];
            if (!target) fail(2, "invalid target '%s'", argv[i]);
            add_target(target);
        } else if (strcmp(argv[i], "--path") == 0 && i + 1 < argc) {
            NSString *path = [NSString stringWithUTF8String:argv[++i]];
            if (!path) fail(2, "invalid path '%s'", argv[i]);
            if (![path isAbsolutePath]) fail(2, "--path requires an absolute path");
            add_path(path);
        } else {
            fail(2, "unknown or incomplete argument '%s'", argv[i]);
        }
    }

    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:
                      [NSString stringWithUTF8String:kScreenApprovalsPath]];
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&error];
    if (!data) {
        if (![fm fileExistsAtPath:path]) {
            fail(1, "ScreenCaptureApprovals.plist not found at %s", path.UTF8String);
        }
        fail(4, "Full Disk Access is required to read ScreenCaptureApprovals.plist (%s) "
                "Grant it to Hammerspoon (or the app running spacectl) in System Settings > "
                "Privacy & Security > Full Disk Access, then retry.",
             error.localizedDescription.UTF8String);
    }

    id plist = nil;
    if (data.length > 0) {
        plist = [NSPropertyListSerialization propertyListWithData:data
                                                          options:NSPropertyListMutableContainersAndLeaves
                                                           format:NULL
                                                            error:&error];
        if (!plist) fail(1, "cannot parse %s: %s", path.UTF8String, error.localizedDescription.UTF8String);
    }
    NSMutableDictionary *entries = nil;
    if (!plist) {
        entries = [NSMutableDictionary dictionary];
    } else if ([plist isKindOfClass:[NSMutableDictionary class]]) {
        entries = (NSMutableDictionary *)plist;
    } else if ([plist isKindOfClass:[NSDictionary class]]) {
        entries = [(NSDictionary *)plist mutableCopy];
    } else {
        fail(1, "unexpected plist format in %s", path.UTF8String);
    }

    for (id key in [entries allKeys]) {
        if ([key isKindOfClass:[NSString class]] && screen_key_is_ours((NSString *)key)) {
            add_target((NSString *)key);
        }
    }

    if (check_only) {
        NSMutableDictionary *summary = [NSMutableDictionary dictionary];
        for (NSString *key in entries) {
            summary[key] = screen_display_value(entries[key]);
        }
        print_screen_json(@{
            @"ok": @YES,
            @"readable": @YES,
            @"wrote": @NO,
            @"path": path,
            @"entries": summary,
        });
        return 0;
    }

    NSString *support_dir = [NSHomeDirectory() stringByAppendingPathComponent:
                             @"Library/Application Support/tile4x"];
    NSString *backup = [support_dir stringByAppendingPathComponent:
                        @"ScreenCaptureApprovals.backup.plist"];
    if (![fm createDirectoryAtPath:support_dir
        withIntermediateDirectories:YES
                         attributes:nil
                              error:&error]) {
        fail(1, "cannot create %s: %s", support_dir.UTF8String, error.localizedDescription.UTF8String);
    }
    if (![fm fileExistsAtPath:backup]) {
        if (![data writeToFile:backup options:NSDataWritingAtomic error:&error]) {
            fail(1, "cannot back up approvals to %s: %s", backup.UTF8String,
                 error.localizedDescription.UTF8String);
        }
        [fm setAttributes:@{ NSFilePosixPermissions: @(0600) }
             ofItemAtPath:backup
                    error:NULL];
    }

    NSDate *future = [NSDate dateWithTimeIntervalSinceNow:
                      100.0 * 365.2425 * 24.0 * 60.0 * 60.0];
    for (NSString *target in targets) {
        NSMutableDictionary *entry = nil;
        id existing = entries[target];
        if ([existing isKindOfClass:[NSDictionary class]]) {
            entry = [(NSDictionary *)existing mutableCopy];
        } else {
            // Old approvals stored a bare NSDate; rewrite them as a dictionary.
            entry = [NSMutableDictionary dictionary];
        }
        entry[@"kScreenCapturePrivacyHintPolicy"] = @(kScreenApprovalPolicy);
        entry[@"kScreenCapturePrivacyHintDate"] = future;
        entry[@"kScreenCaptureApprovalLastAlerted"] = future;
        entry[@"kScreenCaptureApprovalLastUsed"] = future;
        entries[target] = entry;
    }

    NSData *encoded = [NSPropertyListSerialization dataWithPropertyList:entries
                                                                 format:NSPropertyListBinaryFormat_v1_0
                                                                options:0
                                                                  error:&error];
    if (!encoded) fail(1, "cannot encode approvals: %s", error.localizedDescription.UTF8String);
    NSDictionary *old_attrs = [fm attributesOfItemAtPath:path error:NULL];
    NSNumber *perms = old_attrs[NSFilePosixPermissions] ?: @(0600);
    if (![encoded writeToFile:path options:NSDataWritingAtomic error:&error]) {
        fail(1, "cannot write %s: %s (grant Full Disk Access to Hammerspoon or spacectl)",
             path.UTF8String, error.localizedDescription.UTF8String);
    }
    [fm setAttributes:@{ NSFilePosixPermissions: perms } ofItemAtPath:path error:NULL];

    bool replayd_signaled = false;
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/killall"];
    task.arguments = @[ @"-HUP", @"replayd" ];
    NSError *launch_error = nil;
    if ([task launchAndReturnError:&launch_error]) {
        [task waitUntilExit];
        replayd_signaled = task.terminationStatus == 0;
    }

    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    print_screen_json(@{
        @"ok": @YES,
        @"readable": @YES,
        @"wrote": @YES,
        @"path": path,
        @"backup": backup,
        @"future": [formatter stringFromDate:future],
        @"policy": @(kScreenApprovalPolicy),
        @"targets": targets,
        @"replayd_signaled": @(replayd_signaled),
    });
    return 0;
}

static void usage(FILE *stream) {
    fputs("usage: spacectl <command> [args]\n"
          "\n"
          "  check                 report usable APIs (JSON)\n"
          "  spaces                list displays and spaces (JSON)\n"
          "  windows [pid]         list normal windows (JSON)\n"
          "  create-space [name]   create a desktop, print its id\n"
          "  destroy-space <sid>   destroy a desktop\n"
          "  move <wid> <sid> [ms] move a window to a space\n"
          "  move-many <sid> <wid>... move windows together to a space\n"
          "  focus <sid>           make a space current\n"
          "  dock-autohide [on|off] read or set Dock auto-hide\n"
          "  panel-edge <wid> <x> <y> <w> <h> [band | wait <from_x> <to_x> <tol> <timeout_ms>]\n"
          "                        divider lines and the chat input row inside a\n"
          "                        window (JSON)\n"
          "  screen-allow [--check] [--target <id>]... [--path <abs-path>]...\n"
          "                        extend replayd's screen-capture approvals so\n"
          "                        macOS stops asking for Screen Recording (needs\n"
          "                        Full Disk Access; exit 4 without it)\n"
          "  version\n",
          stream);
}

static unsigned long long parse_u64(const char *text, const char *what) {
    char *end = NULL;
    unsigned long long value = strtoull(text, &end, 10);
    if (!end || *end != '\0' || value == 0) fail(2, "invalid %s '%s'", what, text);
    return value;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        (void)[NSWorkspace class];  // keep AppKit loaded for the window server
        if (!load_skylight()) fail(3, "SkyLight is not usable on this macOS");
        if (argc < 2) { usage(stderr); return 2; }

        const char *cmd = argv[1];
        if (strcmp(cmd, "check") == 0) return cmd_check();
        if (strcmp(cmd, "spaces") == 0) return cmd_spaces();
        if (strcmp(cmd, "version") == 0) { puts(SPACECTL_VERSION); return 0; }
        if (strcmp(cmd, "-h") == 0 || strcmp(cmd, "--help") == 0 || strcmp(cmd, "help") == 0) {
            usage(stdout);
            return 0;
        }
        if (strcmp(cmd, "windows") == 0) {
            return cmd_windows(argc >= 3 ? (pid_t)parse_u64(argv[2], "pid") : 0);
        }
        if (strcmp(cmd, "create-space") == 0) return cmd_create_space(argc >= 3 ? argv[2] : NULL);
        if (strcmp(cmd, "destroy-space") == 0 && argc == 3) {
            return cmd_destroy_space(parse_u64(argv[2], "space id"));
        }
        if (strcmp(cmd, "move") == 0 && (argc == 4 || argc == 5)) {
            int timeout = argc == 5 ? (int)parse_u64(argv[4], "timeout") : 2000;
            return cmd_move(@[ @((uint32_t)parse_u64(argv[2], "window id")) ],
                            parse_u64(argv[3], "space id"), timeout);
        }
        if (strcmp(cmd, "move-many") == 0 && argc >= 4) {
            NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
            for (int i = 3; i < argc; i++) {
                uint64_t wid = parse_u64(argv[i], "window id");
                if (wid > UINT32_MAX) fail(2, "invalid window id");
                [ids addObject:@(wid)];
            }
            return cmd_move(ids, parse_u64(argv[2], "space id"), 2000);
        }
        if (strcmp(cmd, "focus") == 0 && argc == 3) {
            return cmd_focus(parse_u64(argv[2], "space id"));
        }
        if (strcmp(cmd, "dock-autohide") == 0 && argc <= 3) {
            return cmd_dock_autohide(argc == 3 ? argv[2] : NULL);
        }
        if (strcmp(cmd, "panel-edge") == 0 && (argc == 7 || argc == 8 || argc == 12)) {
            return cmd_panel_edge(argc, argv);
        }
        if (strcmp(cmd, "screen-allow") == 0) {
            return cmd_screen_allow(argc, argv);
        }
        usage(stderr);
        return 2;
    }
}
