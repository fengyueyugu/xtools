#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <libproc.h>
#import <mach/mach_time.h>
#import <sys/resource.h>
#import <unistd.h>
#import <limits.h>

// Emit only processes belonging to the specified app or explicitly supplied test executables.
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    @autoreleasepool {
        char canonical[PATH_MAX];
        if (!realpath(argv[1], canonical)) return 1;
        NSString *bundle = [NSString stringWithUTF8String:canonical];
        NSString *prefix = [bundle stringByAppendingString:@"/Contents/"];
        NSMutableSet *additional = [NSMutableSet set];
        for (int i=2; i<argc; ++i) {
            if (!realpath(argv[i], canonical)) return 1;
            [additional addObject:[NSString stringWithUTF8String:canonical]];
        }
        int capacity = proc_listallpids(NULL, 0) + 128;
        if (capacity <= 128) return 1;
        pid_t *pids = calloc(capacity, sizeof(*pids));
        if (!pids) return 1;
        int count = proc_listallpids(pids, capacity * sizeof(*pids));
        mach_timebase_info_data_t clock;
        mach_timebase_info(&clock);
        NSMutableArray *items = [NSMutableArray array];
        pid_t mainPID = -1;
        for (int i=0; i<count && i<capacity; ++i) {
            char buffer[PROC_PIDPATHINFO_MAXSIZE];
            if (proc_pidpath(pids[i], buffer, sizeof(buffer)) <= 0) continue;
            NSString *path = [NSString stringWithUTF8String:buffer];
            if ([path hasPrefix:@"/var/"] || [path hasPrefix:@"/tmp/"]) path = [@"/private" stringByAppendingString:path];
            if (!path || (![path hasPrefix:prefix] && ![additional containsObject:path])) continue;
            struct rusage_info_v2 u = {0};
            if (proc_pid_rusage(pids[i], RUSAGE_INFO_V2, (rusage_info_t *)&u) != 0) {
                if (errno == ESRCH) continue;
                fprintf(stderr,"Cannot measure PID %d\n",pids[i]); free(pids); return 1;
            }
            if ([path isEqualToString:[prefix stringByAppendingString:@"MacOS/XTools"]]) mainPID=pids[i];
            double seconds = (double)(u.ri_user_time+u.ri_system_time) * clock.numer/clock.denom/1e9;
            [items addObject:@{@"pid":@(pids[i]), @"start":@(u.ri_proc_start_abstime),
                               @"name":path.lastPathComponent, @"cpu_seconds":@(seconds),
                               @"footprint":@(u.ri_phys_footprint)}];
        }
        free(pids);
        NSUInteger windows=0;
        NSArray *info=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
        for (NSDictionary *w in info) {
            if ([w[(id)kCGWindowOwnerPID] intValue] == mainPID && [w[(id)kCGWindowLayer] intValue] == 0) windows++;
        }
        NSDictionary *result = @{@"processes":items, @"visible_windows":@(windows),
            @"host_active":@(mainPID>0 && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == mainPID)};
        NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
        if (!json || !fwrite(json.bytes, json.length, 1, stdout)) return 1;
    }
    return 0;
}
