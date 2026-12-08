// Build with xcrun clang Scripts/idle-sample.c -o build/idle-sample.
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 2) { fputs("Usage: idle-sample PID\n", stderr); return 2; }
    int pid = atoi(argv[1]);
    if (pid <= 0) return 2;
    struct rusage_info_v2 first, last;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&first) != 0) { perror("proc_pid_rusage"); return 1; }
    uint64_t start = mach_absolute_time();
    sleep(10);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&last) != 0) { perror("proc_pid_rusage"); return 1; }
    if (first.ri_proc_start_abstime != last.ri_proc_start_abstime) return 1;
    uint64_t elapsed = mach_absolute_time() - start;
    uint64_t cpu = last.ri_user_time - first.ri_user_time + last.ri_system_time - first.ri_system_time;
    printf("pid %d, 10 s CPU %.3f%%, physical footprint %.1f MiB, resident %.1f MiB\n",
        pid, 100.0 * (double)cpu / elapsed, last.ri_phys_footprint / 1048576.0, last.ri_resident_size / 1048576.0);
    return 0;
}
