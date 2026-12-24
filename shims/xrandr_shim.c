#define _GNU_SOURCE
#include <X11/Xlib.h>
#include <X11/extensions/Xrandr.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void get_res(unsigned int *w, unsigned int *h, const char **name) {
    *w = 1920;
    *h = 1080;
    *name = "1920x1080";
    FILE *f = fopen("/etc/X11/res-21.conf", "r");
    if (!f) return;
    char line[128];
    while (fgets(line, sizeof(line), f)) {
        if (strstr(line, "4k") || strstr(line, "4K") || strstr(line, "3840")) {
            *w = 3840;
            *h = 2160;
            *name = "3840x2160";
            break;
        }
    }
    fclose(f);
}

XRRScreenResources* XRRGetScreenResources(Display *dpy, Window w) {
    unsigned int rw, rh;
    const char *rn;
    get_res(&rw, &rh, &rn);
    XRRScreenResources *r = calloc(1, sizeof(*r));
    r->noutput = 1;
    r->outputs = calloc(1, sizeof(RROutput));
    r->outputs[0] = 1001;
    r->ncrtc = 1;
    r->crtcs = calloc(1, sizeof(RRCrtc));
    r->crtcs[0] = 1002;
    r->nmode = 1;
    r->modes = calloc(1, sizeof(XRRModeInfo));
    r->modes[0].id = 1003;
    r->modes[0].width = rw;
    r->modes[0].height = rh;
    r->modes[0].dotClock = (unsigned long)rw * (unsigned long)rh * 60UL;
    r->modes[0].hSyncStart = rw;
    r->modes[0].hSyncEnd = rw;
    r->modes[0].hTotal = rw;
    r->modes[0].vSyncStart = rh;
    r->modes[0].vSyncEnd = rh;
    r->modes[0].vTotal = rh;
    r->modes[0].name = strdup(rn);
    r->modes[0].nameLength = (int)strlen(rn);
    return r;
}

XRRScreenResources* XRRGetScreenResourcesCurrent(Display *dpy, Window w) {
    return XRRGetScreenResources(dpy, w);
}

void XRRFreeScreenResources(XRRScreenResources *r) {
    if (!r) return;
    free(r->outputs);
    free(r->crtcs);
    if (r->modes) {
        free(r->modes[0].name);
        free(r->modes);
    }
    free(r);
}

XRROutputInfo* XRRGetOutputInfo(Display *dpy, XRRScreenResources *r, RROutput o) {
    XRROutputInfo *i = calloc(1, sizeof(*i));
    i->name = strdup("screen");
    i->nameLen = 6;
    i->crtc = 1002;
    i->connection = RR_Connected;
    i->nmode = 1;
    i->modes = calloc(1, sizeof(RRMode));
    i->modes[0] = 1003;
    i->ncrtc = 1;
    i->crtcs = calloc(1, sizeof(RRCrtc));
    i->crtcs[0] = 1002;
    return i;
}

void XRRFreeOutputInfo(XRROutputInfo *i) {
    if (!i) return;
    free(i->name);
    free(i->modes);
    free(i->crtcs);
    free(i);
}

XRRCrtcInfo* XRRGetCrtcInfo(Display *dpy, XRRScreenResources *r, RRCrtc c) {
    unsigned int rw, rh;
    const char *rn;
    get_res(&rw, &rh, &rn);
    XRRCrtcInfo *i = calloc(1, sizeof(*i));
    i->width = rw;
    i->height = rh;
    i->mode = 1003;
    i->rotation = RR_Rotate_0;
    i->noutput = 1;
    i->outputs = calloc(1, sizeof(RROutput));
    i->outputs[0] = 1001;
    return i;
}

void XRRFreeCrtcInfo(XRRCrtcInfo *i) {
    if (!i) return;
    free(i->outputs);
    free(i);
}
