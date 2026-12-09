/*
 * aiaudio.c — a microphone / speaker guard for the sandbox launcher
 *
 *   aiaudio <listen-socket> <server-socket> <ready-fifo>
 *
 * Settings come from the launcher (tools.conf + paths.conf), through:
 *   AIAUDIO_NAME      tool name shown in the dialog
 *   AIAUDIO_MIC       no | ask | yes
 *   AIAUDIO_SPEAKER   no | ask | yes
 *   AIAUDIO_DIALOG    zenity-compatible dialog program
 *   AIAUDIO_TITLE     dialog title
 *   AIAUDIO_NOTIFY    notify-send-compatible program
 *   AIAUDIO_LOG       log file
 *   AIAUDIO_TIMEOUT   seconds before an unanswered dialog means "deny"
 *   AIAUDIO_WAIT      seconds a "deny" lasts before it may ask again
 *
 * How it works
 *   Runs OUTSIDE the sandbox. Inside, the tool only sees <listen-socket>, and
 *   talks the PulseAudio protocol to it (what PipeWire's pulse server speaks
 *   too). Every request is read here first, and only then goes to the real
 *   sound server:
 *     - requests not in the list below are refused (load a module, move or
 *       mute other programs' sound, change the system volume, list what other
 *       programs play, ...)
 *     - a new recording / playback stream is refused, asked or let through
 *     - recording is always the default microphone, never a "monitor" (what
 *       your other programs play); playback is the default speaker
 *     - properties are filtered: PipeWire would act on some of them
 *     - no shared memory and no file descriptors cross
 *   Anything it can't parse closes that connection: it fails CLOSED.
 *
 * Life: stdin is a pipe whose other end the sandbox holds. When the sandbox's
 * last process is gone, stdin hangs up and this program ends.
 *
 * Build:  make aiaudio      (only a C compiler, no libraries)
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MAX_CONN    64
#define MAX_CTRL    (256 * 1024)        /* one control packet                  */
#define MAX_FRAME   (16u * 1024 * 1024) /* one audio block (PulseAudio's limit)*/
#define HIGH_WATER  (256 * 1024)        /* stop reading when this much waits   */
#define MAX_IDS     64                  /* streams of one connection           */
#define MAX_PENDING 64
#define HDR         20
#define INVALID     0xFFFFFFFFu
#define OWN_TAG     0xFFFFFF00u         /* tag of requests made by us          */
#define ERR_ACCESS  1u                  /* PA_ERR_ACCESS                       */

enum {                                  /* PulseAudio native protocol commands */
    C_ERROR = 0, C_REPLY = 2, C_CREATE_PLAYBACK = 3, C_DELETE_PLAYBACK = 4,
    C_CREATE_RECORD = 5, C_DELETE_RECORD = 6, C_AUTH = 8, C_SET_CLIENT_NAME = 9,
    C_LOOKUP_SINK = 10, C_LOOKUP_SOURCE = 11, C_DRAIN = 12, C_STAT = 13,
    C_PLAYBACK_LATENCY = 14, C_SERVER_INFO = 20, C_SINK_INFO = 21,
    C_SINK_LIST = 22, C_SOURCE_INFO = 23, C_SOURCE_LIST = 24,
    C_SINK_INPUT_INFO = 29, C_SOURCE_OUTPUT_INFO = 31, C_SUBSCRIBE = 35,
    C_SINK_INPUT_VOLUME = 37, C_CORK_PLAYBACK = 41, C_FLUSH_PLAYBACK = 42,
    C_TRIGGER_PLAYBACK = 43, C_PLAYBACK_NAME = 46, C_RECORD_NAME = 47,
    C_RECORD_LATENCY = 57, C_CORK_RECORD = 58, C_FLUSH_RECORD = 59,
    C_PREBUF_PLAYBACK = 60, C_SINK_INPUT_MUTE = 69, C_PLAYBACK_ATTR = 72,
    C_RECORD_ATTR = 73, C_PLAYBACK_RATE = 74, C_RECORD_RATE = 75,
    C_RECORD_PROPS = 80, C_PLAYBACK_PROPS = 81, C_CLIENT_PROPS = 82,
    C_SOURCE_OUTPUT_VOLUME = 98, C_SOURCE_OUTPUT_MUTE = 99
};

enum perm { NO, ASK, YES };
enum { MIC, SPK };                      /* the two things we guard             */

struct buf { unsigned char *d; size_t off, len, cap; };

struct ids { uint32_t v[MAX_IDS]; int n; };

struct conn {
    int cfd, sfd;                       /* the tool / the real server          */
    struct buf in[2], out[2];           /* 0: tool -> server, 1: the other way */
    size_t body[2];                     /* audio bytes still to pass           */
    int drop[2];                        /* ... or to throw away                */
    int authed, dead;
    struct { uint32_t tag; int kind; } pend[MAX_PENDING];
    int npend;                          /* creates sent, reply not seen        */
    struct ids own[2];                  /* its source-outputs / sink-inputs    */
    struct ids chan[2];                 /* its record / playback channels      */
};

struct held {                           /* a create waiting for your answer    */
    struct conn *c; uint32_t tag; int kind;
    unsigned char *pkt; size_t len;
    struct held *next;
};

static struct conn  *conns[MAX_CONN];
static struct held  *helds;
static enum perm     perm[2];
static pid_t         dlg_pid[2], notify_pid;
static int           dlg_fd[2] = { -1, -1 };
static time_t        denied_until[2];
static long          ask_timeout, deny_wait;
static char          tool[128], title[256], dialog[PATH_MAX], notify[PATH_MAX];
static FILE         *logfp;
static const char   *what[2]  = { "microphone", "speaker" };

static void die(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
    exit(1);
}

static time_t now(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec;
}

static void log_line(const char *verdict, const char *text)
{
    static char last[128];
    static time_t last_at;
    char ts[32], line[128];
    time_t t = time(NULL);
    if (!logfp) return;
    snprintf(line, sizeof line, "%s %s", verdict, text);
    if (t - last_at < 5 && strcmp(line, last) == 0) return;   /* a loop: once is enough */
    snprintf(last, sizeof last, "%s", line);
    last_at = t;
    strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", localtime(&t));
    fprintf(logfp, "%s %s: %-5s %s\n", ts, tool, verdict, text);
}

/* ------------------------------------------------------------------ buffers */

static void put(struct buf *b, const void *d, size_t n)
{
    if (b->off && b->off == b->len) b->off = b->len = 0;
    if (b->len + n > b->cap && b->off) {
        memmove(b->d, b->d + b->off, b->len - b->off);
        b->len -= b->off;
        b->off = 0;
    }
    if (b->len + n > b->cap) {
        b->cap = (b->len + n) * 2;
        b->d = realloc(b->d, b->cap);
        if (!b->d) die("out of memory");
    }
    if (n) memcpy(b->d + b->len, d, n);
    b->len += n;
}
static size_t left(const struct buf *b) { return b->len - b->off; }

static uint32_t rd32(const unsigned char *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}
static void wr32(unsigned char *p, uint32_t v)
{
    p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v;
}
static void put_u32(struct buf *b, uint32_t v)        /* a tagged u32 ('L') */
{
    unsigned char t[5] = { 'L' };
    wr32(t + 1, v);
    put(b, t, 5);
}

/* Send a control packet (a finished tagstruct) to one side. */
static void send_ctrl(struct conn *c, int dir, const void *d, size_t n)
{
    unsigned char h[HDR] = { 0 };
    wr32(h, (uint32_t)n);
    wr32(h + 4, INVALID);
    put(&c->out[dir], h, HDR);
    put(&c->out[dir], d, n);
}

static void refuse(struct conn *c, uint32_t tag)
{
    struct buf b = { 0 };
    put_u32(&b, C_ERROR); put_u32(&b, tag); put_u32(&b, ERR_ACCESS);
    send_ctrl(c, 1, b.d, b.len);
    free(b.d);
}

static int  has_id(const struct ids *s, uint32_t v)
{
    for (int i = 0; i < s->n; i++) if (s->v[i] == v) return 1;
    return 0;
}
static int add_id(struct ids *s, uint32_t v)
{
    if (has_id(s, v)) return 1;
    if (s->n == MAX_IDS) return 0;
    s->v[s->n++] = v;
    return 1;
}
static void del_id(struct ids *s, uint32_t v)
{
    for (int i = 0; i < s->n; i++) if (s->v[i] == v) { s->v[i] = s->v[--s->n]; return; }
}

/* --------------------------------------------------------------- tagstructs */

/* Size of the token at p (n bytes left), without following a property list;
 * 0 = broken. Every token starts with its type. */
static size_t token(const unsigned char *p, size_t n)
{
    size_t s;
    if (!n) return 0;
    switch (p[0]) {
    case 't': { const unsigned char *e = memchr(p + 1, 0, n - 1); s = e ? (size_t)(e - p) + 1 : 0; break; }
    case 'N': case '1': case '0': case 'P': case 'f': s = 1; break;
    case 'B': s = 2; break;
    case 'L': case 'V': s = 5; break;
    case 'R': case 'r': case 'T': case 'U': s = 9; break;
    case 'a': s = 7; break;
    case 'x': if (n < 5) return 0;
              s = rd32(p + 1);
              if (s > MAX_CTRL) return 0;
              s += 5; break;
    case 'm': if (n < 2) return 0;
              s = 2 + (size_t)p[1]; break;
    case 'v': if (n < 2) return 0;
              s = 2 + 4 * (size_t)p[1]; break;
    default: return 0;
    }
    return s <= n ? s : 0;
}

/* Properties that may go to the server. Others (target.object, media.class,
 * stream.capture.sink, node.*, ...) could steer what PipeWire connects. */
static int key_ok(const char *k, int in_format)
{
    static const char *exact[] = {
        "media.name", "media.title", "media.artist", "media.copyright",
        "media.software", "media.language", "media.filename", "media.icon",
        "media.icon_name", "media.role", NULL };
    if (in_format) return strncmp(k, "format.", 7) == 0;
    if (strncmp(k, "application.", 12) == 0 || strncmp(k, "window.", 7) == 0) return 1;
    for (int i = 0; exact[i]; i++) if (strcmp(k, exact[i]) == 0) return 1;
    return 0;
}

/* Copy the property list at p ('P' ... 'N') to out, filtered -> its size, 0 = broken */
static size_t copy_props(const unsigned char *p, size_t n, struct buf *out, int in_format)
{
    size_t o = 1;
    put(out, "P", 1);
    for (;;) {
        size_t k = token(p + o, n - o);
        if (!k) return 0;
        if (p[o] == 'N') { put(out, "N", 1); return o + 1; }
        if (p[o] != 't') return 0;
        size_t l = token(p + o + k, n - o - k);
        if (!l || p[o + k] != 'L') return 0;
        size_t v = token(p + o + k + l, n - o - k - l);
        if (!v || p[o + k + l] != 'x' || v - 5 != rd32(p + o + k + 1)) return 0;
        if (key_ok((const char *)p + o + 1, in_format)) put(out, p + o, k + l + v);
        o += k + l + v;
    }
}

/* Copy a tagstruct with every property list filtered. is_create: also force
 * the default device and "not one program's stream" -> 0 = broken.
 * wants_monitor: the request names a monitor source. */
static int copy_args(const unsigned char *p, size_t n, struct buf *out, int create_kind, int *wants_monitor)
{
    static const char *shape[4] = { "a", "m", "L", "tN" };   /* spec, map, device index, device name */
    size_t o = 0, s;
    int after_props = 0, seen_props = 0, in_format = 0, idx = 0;
    while (o < n) {
        if (!(s = token(p + o, n - o))) return 0;
        if (create_kind >= 0 && idx < 4) {
            if (!strchr(shape[idx], p[o])) return 0;
            if (idx == 2) { put_u32(out, INVALID); goto next; }
            if (idx == 3) {
                if (p[o] == 't') {
                    const char *name = (const char *)p + o + 1;
                    size_t l = strlen(name);
                    if (strcasestr(name, "@DEFAULT_MONITOR@") || (l >= 8 && !strcasecmp(name + l - 8, ".monitor")))
                        *wants_monitor = 1;
                }
                put(out, "N", 1);
                goto next;
            }
        }
        if (after_props) {                     /* direct_on_input: one program's sound */
            after_props = 0;
            if (create_kind == MIC) {
                if (p[o] != 'L') return 0;
                put_u32(out, INVALID);
                goto next;
            }
        }
        if (p[o] == 'P') {
            if (!(s = copy_props(p + o, n - o, out, in_format))) return 0;
            if (!in_format && !seen_props) after_props = seen_props = 1;
            in_format = 0;
            goto next;
        }
        if (p[o] == 'f') {                     /* format: 'f' 'B' encoding 'P' ... */
            if (o + 4 > n || p[o + 1] != 'B' || p[o + 3] != 'P') return 0;
            put(out, p + o, 3);
            s = 3; in_format = 1;
            goto next;
        }
        put(out, p + o, s);
next:
        o += s; idx++;
    }
    return create_kind < 0 || idx >= 4;
}

/* ------------------------------------------------------------- dialog, notice */

static pid_t spawn(char *const argv[], int *out)
{
    int p[2] = { -1, -1 };
    if (out && pipe2(p, O_CLOEXEC) < 0) return -1;
    pid_t pid = fork();
    if (pid == 0) {
        int null = open("/dev/null", O_RDWR);
        prctl(PR_SET_PDEATHSIG, SIGTERM);
        signal(SIGPIPE, SIG_DFL);
        dup2(null, 0); dup2(out ? p[1] : null, 1); dup2(null, 2);
        execvp(argv[0], argv);
        _exit(127);
    }
    if (out) {
        close(p[1]);
        if (pid < 0) close(p[0]); else *out = p[0];
    }
    return pid;
}

/* Allow = until the tool closes; "Only now" = this recording / playback;
 * Deny is the default button, so a key meant for the tool can't allow it. */
static int ask_user(int kind)
{
    if (dlg_pid[kind] > 0) return 1;                          /* already open */
    if (!dialog[0] || (!getenv("WAYLAND_DISPLAY") && !getenv("DISPLAY"))) return 0;
    char t[300], text[400], timeout[40];
    snprintf(t, sizeof t, "--title=%s", title);
    snprintf(text, sizeof text, kind == MIC
        ? "%s wants to use your MICROPHONE.\n\n\"Allow\" lasts until this %s closes."
        : "%s wants to play SOUND.\n\n\"Allow\" lasts until this %s closes.", tool, tool);
    snprintf(timeout, sizeof timeout, "--timeout=%ld", ask_timeout);
    char *argv[] = { dialog, "--question", "--no-markup", "--default-cancel", t,
                     "--ok-label=Allow", "--extra-button=Only now", "--cancel-label=Deny",
                     timeout, "--width=420", "--text", text, NULL };
    dlg_pid[kind] = spawn(argv, &dlg_fd[kind]);
    if (dlg_pid[kind] > 0) return 1;
    dlg_pid[kind] = 0;
    return 0;
}

/* Recording without a dialog: at least you see it. One at a time.
 *
 * The same notice REPLACES the last one instead of piling up in the list:
 * its id (notify-send -p) is kept in $XDG_RUNTIME_DIR, one file per context
 * (tool + what it is about), and handed back with -r. A new context gets its
 * own file, so its own notification. The runtime dir is emptied at logout, so
 * an id never outlives the notification server's session (where it could
 * name another program's notification). Daemons that stack by tag (dunst,
 * notify-osd) get the same key as a hint. Without -p/-r: a plain notice. */
static const char notify_sh[] =
    "n=$1 key=$2; shift 2; d=${XDG_RUNTIME_DIR:-/tmp}/ai-sandbox-notify; f=$d/$key\n"
    "mkdir -p -m 700 \"$d\" 2>/dev/null\n"
    "id=$(cat \"$f\" 2>/dev/null); case $id in ''|*[!0-9]*) id=0;; esac\n"
    "new=$(\"$n\" -p -r \"$id\" -h \"string:x-dunst-stack-tag:$key\""
    " -h \"string:x-canonical-private-synchronous:$key\" \"$@\") || exec \"$n\" \"$@\"\n"
    "case $new in ''|*[!0-9]*) ;; *) printf '%s\\n' \"$new\" > \"$f.$$\" && mv -f \"$f.$$\" \"$f\";; esac\n";

static void notice(const char *what)
{
    if (!notify[0] || notify_pid > 0) return;
    char text[200], key[200];
    snprintf(text, sizeof text, "%s is using your microphone", tool);
    /* key: ai-sandbox-<tool>-<what>, only [A-Za-z0-9._-] (it is a file name) */
    snprintf(key, sizeof key, "ai-sandbox-%s-%s", tool, what);
    for (char *k = key; *k; k++)
        if (!((*k >= 'a' && *k <= 'z') || (*k >= 'A' && *k <= 'Z') || (*k >= '0' && *k <= '9')
              || *k == '.' || *k == '-' || *k == '_')) *k = '_';
    char *argv[] = { "sh", "-c", (char *)notify_sh, "aiaudio-notify", notify, key,
                     "-a", tool, "-i", "audio-input-microphone", "--", title, text, NULL };
    notify_pid = spawn(argv, NULL);
}

/* ------------------------------------------------------------------ streams */

static int forward_create(struct conn *c, int kind, uint32_t tag, const unsigned char *d, size_t n)
{
    if (c->npend == MAX_PENDING || c->chan[kind].n == MAX_IDS) return 0;
    c->pend[c->npend].tag = tag;
    c->pend[c->npend++].kind = kind;
    send_ctrl(c, 0, d, n);
    return 1;
}

static void create(struct conn *c, int kind, uint32_t tag, const unsigned char *d, size_t n)
{
    enum perm p = perm[kind];
    if (p == YES) {
        if (!forward_create(c, kind, tag, d, n)) { refuse(c, tag); return; }
        log_line("allow", what[kind]);
        if (kind == MIC) notice("mic");
        return;
    }
    int queued = 0;
    for (struct held *h = helds; h; h = h->next) if (h->c == c) queued++;
    if (p == ASK && now() >= denied_until[kind] && queued < 8 && ask_user(kind)) {
        struct held *h = calloc(1, sizeof *h);
        if (!h || !(h->pkt = malloc(n))) die("out of memory");
        memcpy(h->pkt, d, n);
        h->c = c; h->tag = tag; h->kind = kind; h->len = n;
        h->next = helds; helds = h;
        return;
    }
    log_line("deny", what[kind]);
    refuse(c, tag);
}

static void answer(int kind, int allow)
{
    struct held **pp = &helds, *h;
    while ((h = *pp)) {
        if (h->kind != kind) { pp = &h->next; continue; }
        *pp = h->next;
        if (!allow || !forward_create(h->c, kind, h->tag, h->pkt, h->len)) refuse(h->c, h->tag);
        free(h->pkt);
        free(h);
    }
}

static void dialog_done(int kind)
{
    char b[64];
    ssize_t n = read(dlg_fd[kind], b, sizeof b - 1);
    if (n < 0) n = 0;
    b[n] = 0;
    close(dlg_fd[kind]);
    dlg_fd[kind] = -1;
    int st = 0;
    while (waitpid(dlg_pid[kind], &st, 0) < 0 && errno == EINTR) ;
    dlg_pid[kind] = 0;
    int code = WIFEXITED(st) ? WEXITSTATUS(st) : -1;
    int once = code == 1 && strncmp(b, "Only now", 8) == 0;
    if (code == 0) perm[kind] = YES;
    if (code != 0 && !once) denied_until[kind] = now() + deny_wait;
    log_line(code == 0 ? "ALLOW" : once ? "ONCE" : "DENY", what[kind]);
    answer(kind, code == 0 || once);
}

/* --------------------------------------------------------------- the filter */

/* One control packet from the tool -> 0 = close the connection */
static int from_tool(struct conn *c, const unsigned char *d, size_t n)
{
    if (n < 10 || d[0] != 'L' || d[5] != 'L') return 0;
    uint32_t cmd = rd32(d + 1), tag = rd32(d + 6);
    const unsigned char *a = d + 10;
    size_t an = n - 10;
    uint32_t arg = an >= 5 && a[0] == 'L' ? rd32(a + 1) : INVALID;
    if (tag >= OWN_TAG) return 0;

    struct buf b = { 0 };
    int ok = 1, kind = -1, monitor = 0;
    if ((cmd == C_AUTH) == c->authed) return 0;        /* first, and only once */

    switch (cmd) {
    case C_AUTH:
        /* version + flags (shared memory, memfd: off); older clients lay
         * their requests out differently, so they are not accepted */
        if (an < 5 || a[0] != 'L' || (arg & 0xFFFF) < 13) return 0;
        c->authed = 1;
        put(&b, d, n);
        wr32(b.d + 11, arg & 0xFFFF);
        send_ctrl(c, 0, b.d, b.len);
        free(b.d);
        return 1;
    case C_CREATE_RECORD:   kind = MIC; break;
    case C_CREATE_PLAYBACK: kind = SPK; break;

    /* only for its own streams */
    case C_SINK_INPUT_INFO: case C_SINK_INPUT_VOLUME: case C_SINK_INPUT_MUTE:
        ok = has_id(&c->own[SPK], arg); break;
    case C_SOURCE_OUTPUT_INFO: case C_SOURCE_OUTPUT_VOLUME: case C_SOURCE_OUTPUT_MUTE:
        ok = has_id(&c->own[MIC], arg); break;

    case C_DELETE_RECORD:   del_id(&c->chan[MIC], arg); break;
    case C_DELETE_PLAYBACK: del_id(&c->chan[SPK], arg); break;

    case C_SET_CLIENT_NAME: case C_LOOKUP_SINK: case C_LOOKUP_SOURCE: case C_DRAIN:
    case C_STAT: case C_PLAYBACK_LATENCY: case C_SERVER_INFO: case C_SINK_INFO:
    case C_SINK_LIST: case C_SOURCE_INFO: case C_SOURCE_LIST: case C_SUBSCRIBE:
    case C_CORK_PLAYBACK: case C_FLUSH_PLAYBACK: case C_TRIGGER_PLAYBACK:
    case C_PLAYBACK_NAME: case C_RECORD_NAME: case C_RECORD_LATENCY:
    case C_CORK_RECORD: case C_FLUSH_RECORD: case C_PREBUF_PLAYBACK:
    case C_PLAYBACK_ATTR: case C_RECORD_ATTR: case C_PLAYBACK_RATE:
    case C_RECORD_RATE: case C_RECORD_PROPS: case C_PLAYBACK_PROPS: case C_CLIENT_PROPS:
        break;
    default: ok = 0;
    }
    if (!ok) {
        char t[40];
        snprintf(t, sizeof t, "request %u", cmd);
        log_line("deny", t);
        refuse(c, tag);
        return 1;
    }
    put(&b, d, 10);
    ok = copy_args(a, an, &b, kind, &monitor);
    if (ok && kind >= 0) {
        if (kind == MIC && monitor) { log_line("deny", "recording what other programs play"); refuse(c, tag); }
        else create(c, kind, tag, b.d, b.len);
    } else if (ok) send_ctrl(c, 0, b.d, b.len);
    free(b.d);
    return ok;
}

/* One control packet from the server -> 0 = close the connection */
static int from_server(struct conn *c, const unsigned char *d, size_t n)
{
    if (n < 10 || d[0] != 'L' || d[5] != 'L') return 0;
    uint32_t cmd = rd32(d + 1), tag = rd32(d + 6);
    if ((cmd == C_REPLY || cmd == C_ERROR) && tag >= OWN_TAG) return 1;   /* ours */
    if (cmd == C_REPLY || cmd == C_ERROR) {
        for (int i = 0; i < c->npend; i++) {
            if (c->pend[i].tag != tag) continue;
            int kind = c->pend[i].kind;
            c->pend[i] = c->pend[--c->npend];
            if (cmd == C_ERROR) break;
            /* reply: channel, stream index, ... */
            if (n < 20 || d[10] != 'L' || d[15] != 'L') return 0;
            uint32_t ch = rd32(d + 11);
            if (kind == MIC) {
                /* maxlength, fragsize, spec, map, source index, source NAME:
                 * if it is a monitor after all, take the stream back */
                size_t o = 10, s = 0;
                for (int k = 0; k < 8; k++) {
                    if (!(s = token(d + o, n - o))) return 0;
                    if (k < 7) o += s;
                }
                size_t l = s >= 2 ? s - 2 : 0;                /* 't' text NUL */
                if (d[o] != 't' && d[o] != 'N') return 0;
                if (d[o] == 't' && l >= 8 && !strcasecmp((const char *)d + o + 1 + l - 8, ".monitor")) {
                    struct buf b = { 0 };
                    put_u32(&b, C_DELETE_RECORD); put_u32(&b, OWN_TAG); put_u32(&b, ch);
                    send_ctrl(c, 0, b.d, b.len);
                    free(b.d);
                    log_line("deny", "recording what other programs play");
                    refuse(c, tag);
                    return 1;
                }
            }
            if (!add_id(&c->chan[kind], ch)) return 0;
            if (c->own[kind].n == MAX_IDS) c->own[kind].n = 0;    /* old ones: long gone */
            add_id(&c->own[kind], rd32(d + 16));
            break;
        }
    }
    send_ctrl(c, 1, d, n);
    return 1;
}

/* Split what arrived into packets. Audio is passed on as it comes. */
static int process(struct conn *c, int dir)
{
    struct buf *in = &c->in[dir];
    for (;;) {
        if (c->body[dir]) {
            size_t k = left(in) < c->body[dir] ? left(in) : c->body[dir];
            if (!k) return 1;
            if (!c->drop[dir]) put(&c->out[dir], in->d + in->off, k);
            in->off += k;
            c->body[dir] -= k;
            continue;
        }
        if (left(in) < HDR) return 1;
        const unsigned char *h = in->d + in->off;
        uint32_t len = rd32(h), ch = rd32(h + 4), flags = rd32(h + 16);
        if (ch == INVALID) {                                   /* control */
            if (len > MAX_CTRL || flags) return 0;
            if (left(in) < HDR + (size_t)len) return 1;
            in->off += HDR + len;
            if (!(dir == 0 ? from_tool : from_server)(c, h + HDR, len)) return 0;
            continue;
        }
        if (len > MAX_FRAME || flags & 0xFFFFFF00u) return 0;  /* shared memory */
        if (dir == 0 && !c->authed) return 0;
        c->body[dir] = len;
        c->drop[dir] = !has_id(&c->chan[dir == 0 ? SPK : MIC], ch);
        if (!c->drop[dir]) put(&c->out[dir], h, HDR);
        in->off += HDR;
    }
}

/* -------------------------------------------------------------- connections */

static int connect_to(const char *path)
{
    struct sockaddr_un sa = { .sun_family = AF_UNIX };
    if (strlen(path) >= sizeof sa.sun_path) return -1;
    strcpy(sa.sun_path, path);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;
    if (connect(fd, (struct sockaddr *)&sa, sizeof sa) < 0) { close(fd); return -1; }
    fcntl(fd, F_SETFL, O_NONBLOCK);
    return fd;
}

static void accept_one(int lfd, const char *server)
{
    int cfd = accept4(lfd, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK), i;
    if (cfd < 0) return;
    for (i = 0; i < MAX_CONN && conns[i]; i++) ;
    int sfd = i < MAX_CONN ? connect_to(server) : -1;
    if (sfd < 0) { close(cfd); return; }
    struct conn *c = calloc(1, sizeof *c);
    if (!c) die("out of memory");
    c->cfd = cfd; c->sfd = sfd;
    conns[i] = c;
}

static void drop_conn(int i)
{
    struct conn *c = conns[i];
    struct held **pp = &helds, *h;
    int waiting[2] = { 0, 0 };
    while ((h = *pp)) {
        if (h->c != c) { waiting[h->kind] = 1; pp = &h->next; continue; }
        *pp = h->next;
        free(h->pkt);
        free(h);
    }
    /* nobody waits for that answer any more: close the dialog */
    for (int k = 0; k < 2; k++) if (dlg_pid[k] > 0 && !waiting[k]) kill(dlg_pid[k], SIGTERM);
    close(c->cfd); close(c->sfd);
    for (int k = 0; k < 2; k++) { free(c->in[k].d); free(c->out[k].d); }
    free(c);
    conns[i] = NULL;
}

static void pump(struct conn *c, int dir, short rev_in, short rev_out)
{
    int from = dir == 0 ? c->cfd : c->sfd, to = dir == 0 ? c->sfd : c->cfd;
    if (rev_in & (POLLIN | POLLHUP | POLLERR)) {
        unsigned char b[65536];
        ssize_t n = read(from, b, sizeof b);      /* (fds sent along are dropped) */
        if (n > 0) { put(&c->in[dir], b, (size_t)n); if (!process(c, dir)) c->dead = 1; }
        else if (n == 0 || (errno != EAGAIN && errno != EINTR)) c->dead = 1;
    }
    struct buf *o = &c->out[dir];
    if (left(o) && (rev_out & POLLOUT || !c->dead)) {
        ssize_t n = send(to, o->d + o->off, left(o), MSG_NOSIGNAL | MSG_DONTWAIT);
        if (n > 0) o->off += (size_t)n;
        else if (n < 0 && errno != EAGAIN && errno != EINTR) c->dead = 1;
    }
}

/* --------------------------------------------------------------------- main */

static enum perm perm_of(const char *var)
{
    const char *v = getenv(var);
    if (v && strcmp(v, "yes") == 0) return YES;
    if (v && strcmp(v, "ask") == 0) return ASK;
    if (v && strcmp(v, "no") == 0)  return NO;
    die("%s must be no, ask or yes", var);
    return NO;
}
static long secs(const char *var)
{
    const char *v = getenv(var);
    char *e;
    long n = v ? strtol(v, &e, 10) : 0;
    if (!v || !*v || *e || n < 1 || n > 86400) die("%s must be 1-86400 seconds", var);
    return n;
}
static void env(const char *var, char *out, size_t size)
{
    const char *v = getenv(var);
    snprintf(out, size, "%s", v ? v : "");
}

int main(int argc, char **argv)
{
    if (argc != 4) die("usage: aiaudio <listen-socket> <server-socket> <ready-fifo>");
    perm[MIC] = perm_of("AIAUDIO_MIC");
    perm[SPK] = perm_of("AIAUDIO_SPEAKER");
    ask_timeout = secs("AIAUDIO_TIMEOUT");
    deny_wait   = secs("AIAUDIO_WAIT");
    env("AIAUDIO_NAME", tool, sizeof tool);
    env("AIAUDIO_TITLE", title, sizeof title);
    env("AIAUDIO_DIALOG", dialog, sizeof dialog);
    env("AIAUDIO_NOTIFY", notify, sizeof notify);
    const char *lp = getenv("AIAUDIO_LOG");
    if (lp && *lp && (logfp = fopen(lp, "ae"))) setvbuf(logfp, NULL, _IOLBF, 0);

    signal(SIGPIPE, SIG_IGN);
    signal(SIGINT, SIG_IGN);
    signal(SIGQUIT, SIG_IGN);
    signal(SIGCHLD, SIG_DFL);
    umask(077);

    struct sockaddr_un sa = { .sun_family = AF_UNIX };
    if (strlen(argv[1]) >= sizeof sa.sun_path) die("socket path too long: %s", argv[1]);
    strcpy(sa.sun_path, argv[1]);
    int lfd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (lfd < 0 || bind(lfd, (struct sockaddr *)&sa, sizeof sa) < 0 || listen(lfd, 16) < 0)
        die("%s: %s", argv[1], strerror(errno));

    int rfd = open(argv[3], O_WRONLY | O_NONBLOCK | O_CLOEXEC);
    if (rfd < 0 || write(rfd, "ready\n", 6) != 6) die("%s: %s", argv[3], strerror(errno));
    close(rfd);

    for (;;) {
        struct pollfd p[4 + 2 * MAX_CONN];
        int slot[2 * MAX_CONN], np = 4;
        int room = 0;
        for (int i = 0; i < MAX_CONN; i++) room |= !conns[i];
        p[0] = (struct pollfd){ .fd = 0 };                     /* hang-up only */
        p[1] = (struct pollfd){ .fd = room ? lfd : -1, .events = POLLIN };
        p[2] = (struct pollfd){ .fd = dlg_fd[0], .events = POLLIN };
        p[3] = (struct pollfd){ .fd = dlg_fd[1], .events = POLLIN };
        for (int i = 0; i < MAX_CONN; i++) {
            struct conn *c = conns[i];
            if (!c) continue;
            short ce = 0, se = 0;
            if (left(&c->out[0]) < HIGH_WATER && left(&c->out[1]) < HIGH_WATER) ce |= POLLIN;
            if (left(&c->out[1]) < HIGH_WATER) se |= POLLIN;
            if (left(&c->out[1])) ce |= POLLOUT;
            if (left(&c->out[0])) se |= POLLOUT;
            slot[np - 4] = i; p[np++] = (struct pollfd){ .fd = c->cfd, .events = ce };
            slot[np - 4] = i; p[np++] = (struct pollfd){ .fd = c->sfd, .events = se };
        }
        if (poll(p, (nfds_t)np, notify_pid > 0 ? 1000 : -1) < 0 && errno != EINTR) break;
        if (p[0].revents & (POLLHUP | POLLERR | POLLNVAL)) break;   /* sandbox gone */

        if (notify_pid > 0 && waitpid(notify_pid, NULL, WNOHANG) != 0) notify_pid = 0;
        for (int k = 4; k < np; k += 2) {
            struct conn *c = conns[slot[k - 4]];
            short cr = p[k].revents, sr = p[k + 1].revents;
            pump(c, 0, p[k].events & POLLIN ? cr : cr & (POLLHUP | POLLERR), sr);
            pump(c, 1, p[k + 1].events & POLLIN ? sr : sr & (POLLHUP | POLLERR), cr);
            if (c->dead) drop_conn(slot[k - 4]);
        }
        for (int k = 0; k < 2; k++) if (dlg_fd[k] >= 0 && p[2 + k].revents) dialog_done(k);
        if (p[1].revents & POLLIN) accept_one(lfd, argv[2]);
    }
    for (int k = 0; k < 2; k++) if (dlg_pid[k] > 0) kill(dlg_pid[k], SIGTERM);
    unlink(argv[1]);
    return 0;
}
