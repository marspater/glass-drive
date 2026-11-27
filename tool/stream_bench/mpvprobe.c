// Windowless mpv probe on IINA's bundled libmpv (vo=null, ao=null: no window,
// no sound). Times what IINA's player core does: load -> first frame
// (playback-restart), N seconds of real-time playback (stalls on the demuxer
// cache), then keyframe seeks. Prints one JSON object on stdout.
//
//   mpvprobe <src> <frac,frac,...> <playSecs> [mpv-option=value ...]
//
// Built by run_bench.sh: clang -O2 mpvprobe.c -Wl,<libmpv> -Wl,-rpath,<Frameworks>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// The few libmpv symbols used (client.h ABI, stable since libmpv 1.x).
typedef struct mpv_handle mpv_handle;
typedef struct { int event_id; int error; uint64_t reply_userdata; void *data; } mpv_event;
typedef struct { const char *name; int format; void *data; } mpv_event_property;
mpv_handle *mpv_create(void);
int mpv_initialize(mpv_handle *);
int mpv_set_option_string(mpv_handle *, const char *, const char *);
int mpv_command(mpv_handle *, const char **);
mpv_event *mpv_wait_event(mpv_handle *, double);
char *mpv_get_property_string(mpv_handle *, const char *);
int mpv_observe_property(mpv_handle *, uint64_t, const char *, int);
void mpv_free(void *);
void mpv_terminate_destroy(mpv_handle *);
enum { EV_SHUTDOWN = 1, EV_END_FILE = 7, EV_FILE_LOADED = 8, EV_RESTART = 21, EV_PROP = 22 };
enum { FMT_FLAG = 3 };

static double now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1e3 + ts.tv_nsec / 1e6;
}

static void on_alarm(int sig) {
  (void)sig;
  const char msg[] = "{\"error\":\"timeout\"}\n";
  write(1, msg, sizeof msg - 1);
  _exit(3);
}

static mpv_handle *h;
static int stalls = 0, paused_for_cache = 0;
static double stall_start = 0, stall_ms = 0;

// Waits for event id `want` until deadline; tracks cache stalls on the way.
// Returns 1 on the event, 0 on deadline, -1 if the file ended or failed.
static int wait_for(int want, double deadline) {
  for (;;) {
    double left = (deadline - now_ms()) / 1e3;
    if (left <= 0) return 0;
    mpv_event *e = mpv_wait_event(h, left);
    if (e->event_id == EV_PROP) {
      mpv_event_property *p = e->data;
      if (p->format == FMT_FLAG && p->data) {
        int v = *(int *)p->data;
        if (v && !paused_for_cache) { stalls++; stall_start = now_ms(); }
        if (!v && paused_for_cache) stall_ms += now_ms() - stall_start;
        paused_for_cache = v;
      }
    }
    if (e->event_id == want) return 1;
    if (e->event_id == EV_END_FILE || e->event_id == EV_SHUTDOWN) return -1;
  }
}

static void print_prop(const char *key, const char *prop, int quote) {
  char *v = mpv_get_property_string(h, prop);
  if (quote) printf(",\"%s\":\"%s\"", key, v ? v : "");
  else printf(",\"%s\":%s", key, v && *v ? v : "null");
  if (v) mpv_free(v);
}

int main(int argc, char **argv) {
  if (argc < 4) {
    fprintf(stderr, "usage: mpvprobe <src> <fracs> <playSecs> [opt=val ...]\n");
    return 2;
  }
  const char *timeout = getenv("PROBE_TIMEOUT");
  signal(SIGALRM, on_alarm);
  alarm(timeout ? atoi(timeout) : 180);

  h = mpv_create();
  if (!h) return 4;
  const char *base[][2] = {
      {"vo", "null"}, {"ao", "null"}, {"config", "no"}, {"terminal", "no"},
      {"load-scripts", "no"}, {"ytdl", "no"}, {"input-default-bindings", "no"},
      {"keep-open", "yes"}, {"idle", "yes"},
  };
  for (size_t i = 0; i < sizeof base / sizeof *base; i++) mpv_set_option_string(h, base[i][0], base[i][1]);
  for (int i = 4; i < argc; i++) {
    char *kv = strdup(argv[i]), *eq = strchr(kv, '=');
    if (!eq) { fprintf(stderr, "bad option %s\n", argv[i]); return 2; }
    *eq = 0;
    if (mpv_set_option_string(h, kv, eq + 1) < 0) { fprintf(stderr, "mpv rejected %s\n", kv); return 2; }
    free(kv);
  }
  if (mpv_initialize(h) < 0) return 4;
  mpv_observe_property(h, 1, "paused-for-cache", FMT_FLAG);

  double t0 = now_ms();
  const char *load[] = {"loadfile", argv[1], NULL};
  mpv_command(h, load);
  int ok = wait_for(EV_FILE_LOADED, t0 + 120e3);
  double loaded = now_ms() - t0;
  if (ok == 1) ok = wait_for(EV_RESTART, t0 + 120e3);
  double ttff = now_ms() - t0;
  if (ok != 1) { printf("{\"error\":\"load failed\",\"state\":%d}\n", ok); return 5; }

  printf("{\"mode\":\"mpv\",\"loadedMs\":%.1f,\"ttffMs\":%.1f", loaded, ttff);
  print_prop("format", "file-format", 1);
  print_prop("vcodec", "video-codec", 1);
  print_prop("viaNetwork", "demuxer-via-network", 1);

  // Real-time playback from the start: does the cache keep up?
  double play_secs = atof(argv[3]);
  if (play_secs > 0) {
    stalls = 0; stall_ms = 0;
    double end = now_ms() + play_secs * 1e3;
    while (wait_for(-12345, end) == 1) {}
    if (paused_for_cache) stall_ms += now_ms() - stall_start;
    printf(",\"playSecs\":%.0f,\"stalls\":%d,\"stallMs\":%.0f", play_secs, stalls, stall_ms);
    print_prop("playPos", "time-pos", 0);
    print_prop("cacheAheadS", "demuxer-cache-duration", 0);
  }

  printf(",\"seeks\":[");
  char *fracs = strdup(argv[2]);
  int first = 1;
  for (char *f = strtok(fracs, ","); f; f = strtok(NULL, ",")) {
    char pct[32];
    snprintf(pct, sizeof pct, "%.3f", atof(f) * 100);
    const char *seek[] = {"seek", pct, "absolute-percent+keyframes", NULL};
    double t = now_ms();
    mpv_command(h, seek);
    int r = wait_for(EV_RESTART, t + 60e3);
    printf("%s{\"frac\":%s,\"ms\":%.1f,\"ok\":%s}", first ? "" : ",", f, now_ms() - t, r == 1 ? "true" : "false");
    first = 0;
  }
  printf("]}\n");
  fflush(stdout);
  mpv_terminate_destroy(h);
  return 0;
}
