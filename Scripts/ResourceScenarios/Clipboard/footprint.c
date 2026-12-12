#include <libproc.h>
#include <sys/resource.h>
#include <unistd.h>

double memoryMB(void) {
    struct rusage_info_v2 ru = {0};
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V2, (rusage_info_t *)&ru)) return -1;
    return ru.ri_phys_footprint / 1048576.0;
}
