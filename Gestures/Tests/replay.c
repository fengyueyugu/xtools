// Offline hardware-frame replay. Link this tool to the same Rust library as the helper.
// stdin: R relativeTime hardwareTime device frame n path,phase,finger,x,y ...
#define main hardware_entry_point
#include "../Capture/main.c"
#undef main

int main(int argc, char **argv) {
    preview = true;
    uint32_t mask = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--actions") == 0) preview = false;
        else if (strcmp(argv[i], "--patterns") == 0 && i + 1 < argc) {
            char *end = NULL;
            unsigned long bits = strtoul(argv[++i], &end, 10);
            if (!end || *end || bits > UINT32_MAX) return 64;
            mask = (uint32_t)bits;
        } else return 64;
    }
    char line[4096];
    while (fgets(line,sizeof(line),stdin)) {
        if (line[0] != 'R') continue;
        double relative, hardware;
        int index, frame, n, offset;
        if (sscanf(line, "R %lf %lf %d %d %d%n", &relative,&hardware,&index,&frame,&n,&offset) != 5 ||
            index < 0 || index >= 16 || n < 0 || n > 32) return 65;
        MTContact contacts[32] = {0};
        for (int i=0; i<n; i++) {
            int used = 0;
            MTContact *p = &contacts[i];
            if (sscanf(line+offset," %d,%d,%d,%f,%f%n",&p->pathID,&p->phase,&p->fingerID,&p->x,&p->y,&used) != 5)
                return 65;
            offset += used;
        }
        Device *d = &devices[index];
        if (!d->recognizer) {
            d->recognizer = pad_recognizer_create();
            pad_set_multifinger_mask(d->recognizer, mask);
            d->requireFreshStart = !preview;
            d->device = d;
            if ((size_t)index+1 > deviceCount) deviceCount = (size_t)index+1;
        }
        if (frameCallback(d, contacts, n, hardware, frame) != 0) return 1;
    }
    return 0;
}
