// SPDX-License-Identifier: MIT
/*
 * r0s-gnss-hidl-client: the Galaxy S22 GNSS HAL's only client. It speaks
 * hwbinder by hand (no libhidlbase, no NDK: HIDL has none), gets
 * android.hardware.gnss@1.0::IGnss/default from hwservicemanager (served by
 * Samsung's vendor.samsung.hardware.gnss@2.1-service, whose implementation
 * talks to gpsd on @GNSSND), registers an IGnssCallback, asks for standalone
 * fixes once a second and writes every NMEA sentence the HAL reports to
 * OUT (a FIFO or "-" for stdout), one per line. device/r0s/GNSS.md.
 *
 *   r0s-gnss-hidl-client OUT [INSTANCE]      INSTANCE defaults to "default"
 *
 * Transaction codes and parcel layouts were read from the stock
 * android.hardware.gnss@1.0.so and libhidlbase.so proxies (BpHwGnss,
 * BpHwGnssCallback, BpHwServiceManager, Parcel):
 *   IServiceManager@1.0  get = 1 (string fqName, string name) -> interface
 *   IGnss@1.0            setCallback = 1, start = 2, stop = 3,
 *                        setPositionMode = 8 (u8 mode, u32 recurrence,
 *                        u32 minIntervalMs, u32 accuracy, u32 timeMs)
 *   IGnssCallback@1.0    location 1, status 2, svStatus 3, nmea 4
 *                        (i64 timestamp, string), capabilities 5, ...;
 *                        all two-way (flags 0): each gets a reply.
 * A parcel is: the interface name as a C string padded to 4 bytes, then
 * the arguments (u8 and bool padded to 4, i64 as 8 bytes, a string as a
 * binder_buffer_object for the 16-byte hidl_string with a child buffer for
 * its characters, an interface as a flat_binder_object). Replies start
 * with the status, an int32 that is 0 for OK.
 *
 * Positions are not printed: the callback for them only logs that one
 * came. NMEA (which carries them) goes only to OUT.
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/android/binder.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define MAP_SIZE	(1024 * 1024)
#define PACK(a, b, c, d) (((uint32_t)(a) << 24) | ((b) << 16) | ((c) << 8) | (d))
#define HIDL_INTERFACE_CHAIN	PACK(0x0f, 'C', 'H', 'N')
#define HIDL_DESCRIPTOR		PACK(0x0f, 'D', 'S', 'C')
#define HIDL_PING		PACK(0x0f, 'P', 'N', 'G')

#define SM_DESC		"android.hidl.manager@1.0::IServiceManager"
#define GNSS_DESC	"android.hardware.gnss@1.0::IGnss"
#define CB_DESC		"android.hardware.gnss@1.0::IGnssCallback"
#define BASE_DESC	"android.hidl.base@1.0::IBase"

static int bfd;
static int out_fd = -1;
static unsigned long nmea_count, gsv_count, gga_fix_count, loc_count;
static volatile sig_atomic_t stats_due;

static void say(const char *fmt, ...)
{
	va_list ap;

	fprintf(stderr, "r0s-gnss-hidl-client: ");
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
}

/* ---- parcel -------------------------------------------------------- */

struct hidl_string {
	const char *buf;
	uint32_t size;
	uint8_t owns;
	uint8_t pad[3];
};

struct hidl_vec {
	const void *buf;
	uint32_t size;
	uint8_t owns;
	uint8_t pad[3];
};

struct parcel {
	uint8_t data[1024];
	size_t len;
	binder_size_t offs[16];
	size_t noffs;
	size_t buffers_size;
};

static void p_put(struct parcel *p, const void *v, size_t n)
{
	size_t padded = (n + 3) & ~(size_t)3;

	if (p->len + padded > sizeof(p->data)) {
		say("parcel overflow");
		exit(1);
	}
	memcpy(p->data + p->len, v, n);
	memset(p->data + p->len + n, 0, padded - n);
	p->len += padded;
}

static void p_cstr(struct parcel *p, const char *s) { p_put(p, s, strlen(s) + 1); }
static void p_u32(struct parcel *p, uint32_t v) { p_put(p, &v, 4); }
static void p_u8(struct parcel *p, uint8_t v) { p_put(p, &v, 1); }

static size_t p_object(struct parcel *p, const void *obj, size_t n)
{
	p->offs[p->noffs] = p->len;
	p_put(p, obj, n);
	return p->noffs++;
}

/* writeBuffer() / writeEmbeddedBuffer(): returns the object's index */
static size_t p_buffer(struct parcel *p, const void *buf, size_t n,
		       long parent, size_t parent_offset)
{
	struct binder_buffer_object o = {
		.hdr.type = BINDER_TYPE_PTR,
		.buffer = (uintptr_t)buf,
		.length = n,
	};

	if (parent >= 0) {
		o.flags = BINDER_BUFFER_FLAG_HAS_PARENT;
		o.parent = parent;
		o.parent_offset = parent_offset;
	}
	p->buffers_size += (n + 7) & ~(size_t)7;
	return p_object(p, &o, sizeof(o));
}

/* A top-level hidl_string argument; *hs must outlive the transaction. */
static void p_string(struct parcel *p, struct hidl_string *hs, const char *s)
{
	size_t idx;

	hs->buf = s;
	hs->size = strlen(s);
	hs->owns = 0;
	idx = p_buffer(p, hs, sizeof(*hs), -1, 0);
	p_buffer(p, s, hs->size + 1, idx, 0);
}

static void p_local_binder(struct parcel *p, void *cookie)
{
	struct flat_binder_object o = {
		.hdr.type = BINDER_TYPE_BINDER,
		.flags = FLAT_BINDER_FLAG_ACCEPTS_FDS,
		.binder = (uintptr_t)cookie,
		.cookie = (uintptr_t)cookie,
	};

	p_object(p, &o, sizeof(o));
}

/* ---- binder I/O ---------------------------------------------------- */

static int bwrite(const void *buf, size_t n)
{
	struct binder_write_read bwr = {
		.write_size = n,
		.write_buffer = (uintptr_t)buf,
	};

	if (ioctl(bfd, BINDER_WRITE_READ, &bwr) < 0) {
		say("BINDER_WRITE_READ (write): %s", strerror(errno));
		return -1;
	}
	return 0;
}

static void free_buffer(binder_uintptr_t buf)
{
	struct {
		uint32_t cmd;
		binder_uintptr_t buf;
	} __attribute__((packed)) c = { BC_FREE_BUFFER, buf };

	bwrite(&c, sizeof(c));
}

static void send_parcel(uint32_t cmd, uint32_t handle, uint32_t code,
			struct parcel *p, uint32_t flags)
{
	struct {
		uint32_t cmd;
		struct binder_transaction_data_sg sg;
	} __attribute__((packed)) c;

	memset(&c, 0, sizeof(c));
	c.cmd = cmd;
	c.sg.transaction_data.target.handle = handle;
	c.sg.transaction_data.code = code;
	c.sg.transaction_data.flags = flags | TF_ACCEPT_FDS;
	c.sg.transaction_data.data_size = p->len;
	c.sg.transaction_data.offsets_size = p->noffs * sizeof(binder_size_t);
	c.sg.transaction_data.data.ptr.buffer = (uintptr_t)p->data;
	c.sg.transaction_data.data.ptr.offsets = (uintptr_t)p->offs;
	c.sg.buffers_size = p->buffers_size;
	bwrite(&c, sizeof(c));
}

static void reply_status(int32_t status)
{
	struct parcel p = { 0 };

	p_u32(&p, (uint32_t)status);
	send_parcel(BC_REPLY_SG, 0, 0, &p, 0);
}

/* ---- the callback object -------------------------------------------- */

static char cb_cookie;	/* its address is the local binder's identity */

static const struct hidl_string *arg_string(const struct binder_transaction_data *t,
					    unsigned int idx)
{
	const binder_size_t *offs = (const void *)(uintptr_t)t->data.ptr.offsets;
	const uint8_t *data = (const void *)(uintptr_t)t->data.ptr.buffer;
	const struct binder_buffer_object *o;

	if ((idx + 1) * sizeof(binder_size_t) > t->offsets_size)
		return NULL;
	o = (const void *)(data + offs[idx]);
	if (o->hdr.type != BINDER_TYPE_PTR || o->length < sizeof(struct hidl_string))
		return NULL;
	return (const void *)(uintptr_t)o->buffer;
}

static void on_nmea(const char *s, uint32_t n)
{
	char line[512];

	if (n >= sizeof(line) - 1)
		n = sizeof(line) - 2;
	memcpy(line, s, n);
	while (n && (line[n - 1] == '\n' || line[n - 1] == '\r'))
		n--;
	line[n++] = '\n';
	nmea_count++;
	if (n > 7 && !memcmp(line + 3, "GSV", 3))
		gsv_count++;
	if (n > 7 && !memcmp(line + 3, "GGA", 3)) {
		/* field 6 is the fix quality; count, never print, fixes */
		const char *f = line;
		int commas = 0;

		while (*f && commas < 6)
			if (*f++ == ',')
				commas++;
		if (*f >= '1' && *f <= '9')
			gga_fix_count++;
	}
	if (out_fd >= 0 && write(out_fd, line, n) < 0 && errno != EAGAIN)
		say("NMEA write: %s", strerror(errno));
}

static void reply_chain(void)
{
	static struct hidl_string names[2];
	static struct hidl_vec vec;
	struct parcel p = { 0 };
	size_t v, a;

	names[0] = (struct hidl_string){ CB_DESC, sizeof(CB_DESC) - 1, 0, { 0 } };
	names[1] = (struct hidl_string){ BASE_DESC, sizeof(BASE_DESC) - 1, 0, { 0 } };
	vec = (struct hidl_vec){ names, 2, 0, { 0 } };
	p_u32(&p, 0);
	v = p_buffer(&p, &vec, sizeof(vec), -1, 0);
	a = p_buffer(&p, names, sizeof(names), v, 0);
	p_buffer(&p, CB_DESC, sizeof(CB_DESC), a, 0);
	p_buffer(&p, BASE_DESC, sizeof(BASE_DESC), a, sizeof(struct hidl_string));
	send_parcel(BC_REPLY_SG, 0, 0, &p, 0);
}

static void reply_descriptor(void)
{
	static struct hidl_string d;
	struct parcel p = { 0 };

	p_u32(&p, 0);
	p_string(&p, &d, CB_DESC);
	send_parcel(BC_REPLY_SG, 0, 0, &p, 0);
}

static void on_transaction(const struct binder_transaction_data *t)
{
	bool oneway = t->flags & TF_ONE_WAY;
	const struct hidl_string *hs;
	static bool caps_logged;

	switch (t->code) {
	case 1:
		loc_count++;
		if (loc_count == 1 || loc_count % 60 == 0)
			say("location callback #%lu (not printed)", loc_count);
		break;
	case 2:
		say("status callback");
		break;
	case 3:
		break;
	case 4:
		hs = arg_string(t, 0);
		if (hs && hs->buf)
			on_nmea(hs->buf, hs->size);
		break;
	case 5:
		if (!caps_logged)
			say("capabilities callback");
		caps_logged = true;
		break;
	case HIDL_INTERFACE_CHAIN:
		if (!oneway)
			reply_chain();
		return;
	case HIDL_DESCRIPTOR:
		if (!oneway)
			reply_descriptor();
		return;
	case HIDL_PING:
		break;
	default:
		say("callback code %#x (answered OK)", t->code);
		break;
	}
	if (!oneway)
		reply_status(0);
}

/*
 * Read and handle what the driver returns. With want_reply, return once the
 * reply to our transaction arrives (copied into *reply, its buffer freed by
 * the caller), else loop forever as the looper.
 */
static int handle_input(bool want_reply, struct binder_transaction_data *reply)
{
	uint32_t rbuf[512];

	for (;;) {
		struct binder_write_read bwr = {
			.read_size = sizeof(rbuf),
			.read_buffer = (uintptr_t)rbuf,
		};
		uint8_t *ptr, *end;

		if (ioctl(bfd, BINDER_WRITE_READ, &bwr) < 0) {
			if (errno == EINTR) {
				if (stats_due) {
					stats_due = 0;
					say("so far: %lu NMEA sentences, %lu GSV, %lu GGA with a fix, %lu locations",
					    nmea_count, gsv_count, gga_fix_count, loc_count);
				}
				continue;
			}
			say("BINDER_WRITE_READ (read): %s", strerror(errno));
			return -1;
		}
		ptr = (uint8_t *)rbuf;
		end = ptr + bwr.read_consumed;
		while (ptr < end) {
			uint32_t cmd = *(uint32_t *)ptr;

			ptr += 4;
			switch (cmd) {
			case BR_NOOP:
			case BR_TRANSACTION_COMPLETE:
			case BR_SPAWN_LOOPER:
			case BR_FINISHED:
				break;
			case BR_INCREFS:
			case BR_ACQUIRE:
			case BR_RELEASE:
			case BR_DECREFS: {
				struct binder_ptr_cookie *pc = (void *)ptr;
				struct {
					uint32_t cmd;
					struct binder_ptr_cookie pc;
				} __attribute__((packed)) c = { 0, *pc };

				ptr += sizeof(*pc);
				if (cmd == BR_INCREFS || cmd == BR_ACQUIRE) {
					c.cmd = cmd == BR_INCREFS ? BC_INCREFS_DONE : BC_ACQUIRE_DONE;
					bwrite(&c, sizeof(c));
				}
				break;
			}
			case BR_TRANSACTION: {
				struct binder_transaction_data *t = (void *)ptr;

				ptr += sizeof(*t);
				on_transaction(t);
				free_buffer(t->data.ptr.buffer);
				break;
			}
			case BR_REPLY: {
				struct binder_transaction_data *t = (void *)ptr;

				ptr += sizeof(*t);
				if (want_reply) {
					*reply = *t;
					return 0;
				}
				free_buffer(t->data.ptr.buffer);
				break;
			}
			case BR_DEAD_REPLY:
				say("dead reply");
				return -1;
			case BR_FAILED_REPLY:
				say("failed reply");
				return -1;
			case BR_DEAD_BINDER:
				say("the HAL died");
				exit(1);
			case BR_ERROR:
				say("BR_ERROR %d", *(int32_t *)ptr);
				ptr += 4;
				break;
			default:
				say("unhandled return %#x", cmd);
				return -1;
			}
		}
	}
}

/* Transact; on success *status is the reply's status and *rest its next word. */
static int call(uint32_t handle, uint32_t code, struct parcel *p,
		int32_t *status, uint32_t *rest, struct binder_transaction_data *keep)
{
	struct binder_transaction_data r;
	const int32_t *w;

	send_parcel(BC_TRANSACTION_SG, handle, code, p, 0);
	if (handle_input(true, &r) < 0)
		return -1;
	w = (const void *)(uintptr_t)r.data.ptr.buffer;
	*status = r.data_size >= 4 ? w[0] : -1;
	if (rest)
		*rest = r.data_size >= 8 ? (uint32_t)w[1] : 0;
	if (keep)
		*keep = r;
	else
		free_buffer(r.data.ptr.buffer);
	return 0;
}

static int get_service(const char *fq, const char *inst, uint32_t *handle)
{
	struct hidl_string a, b;
	struct parcel p = { 0 };
	struct binder_transaction_data r;
	const binder_size_t *offs;
	const struct flat_binder_object *o;
	int32_t status;

	p_cstr(&p, SM_DESC);
	p_string(&p, &a, fq);
	p_string(&p, &b, inst);
	if (call(0, 1, &p, &status, NULL, &r) < 0)
		return -1;
	if (status != 0 || r.offsets_size < sizeof(binder_size_t)) {
		say("hwservicemanager: %s/%s not found (status %d)", fq, inst, status);
		free_buffer(r.data.ptr.buffer);
		return -1;
	}
	offs = (const void *)(uintptr_t)r.data.ptr.offsets;
	o = (const void *)((uint8_t *)(uintptr_t)r.data.ptr.buffer + offs[0]);
	if (o->hdr.type != BINDER_TYPE_HANDLE) {
		say("hwservicemanager returned object type %#x", o->hdr.type);
		free_buffer(r.data.ptr.buffer);
		return -1;
	}
	*handle = o->handle;
	{
		/* keep our own strong reference once the reply is freed */
		struct {
			uint32_t c1, h1, c2, h2;
		} c = { BC_INCREFS, *handle, BC_ACQUIRE, *handle };
		bwrite(&c, sizeof(c));
	}
	free_buffer(r.data.ptr.buffer);
	return 0;
}

static void on_alarm(int sig)
{
	(void)sig;
	stats_due = 1;
	alarm(30);
}

static void on_signal(int sig)
{
	(void)sig;
	say("stopping: %lu NMEA sentences, %lu GSV, %lu GGA with a fix, %lu locations",
	    nmea_count, gsv_count, gga_fix_count, loc_count);
	_exit(0);
}

int main(int argc, char **argv)
{
	struct binder_version ver = { 0 };
	struct parcel p;
	uint32_t gnss, ok;
	int32_t status;
	const char *inst = argc > 2 ? argv[2] : "default";
	uint32_t zero = 0;

	if (argc < 2) {
		fprintf(stderr, "usage: r0s-gnss-hidl-client OUT|- [INSTANCE]\n");
		return 2;
	}
	setvbuf(stderr, NULL, _IOLBF, 0);
	if (strcmp(argv[1], "-")) {
		out_fd = open(argv[1], O_RDWR | O_NONBLOCK | O_CLOEXEC);
		if (out_fd < 0) {
			say("%s: %s", argv[1], strerror(errno));
			return 1;
		}
	} else {
		out_fd = 1;
	}
	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);

	bfd = open("/dev/hwbinder", O_RDWR | O_CLOEXEC);
	if (bfd < 0) {
		say("/dev/hwbinder: %s", strerror(errno));
		return 1;
	}
	if (ioctl(bfd, BINDER_VERSION, &ver) < 0 ||
	    ver.protocol_version != BINDER_CURRENT_PROTOCOL_VERSION) {
		say("binder version %d, want %d", ver.protocol_version,
		    BINDER_CURRENT_PROTOCOL_VERSION);
		return 1;
	}
	if (mmap(NULL, MAP_SIZE, PROT_READ, MAP_PRIVATE | MAP_NORESERVE, bfd, 0) == MAP_FAILED) {
		say("mmap: %s", strerror(errno));
		return 1;
	}
	ioctl(bfd, BINDER_SET_MAX_THREADS, &zero);

	/* the HAL registers a moment after hwservicemanager is up */
	for (int i = 0; get_service(GNSS_DESC, inst, &gnss) < 0; i++) {
		if (i >= 30)
			return 1;
		sleep(1);
	}
	say("got %s/%s (handle %u)", GNSS_DESC, inst, gnss);

	memset(&p, 0, sizeof(p));
	p_cstr(&p, GNSS_DESC);
	p_local_binder(&p, &cb_cookie);
	if (call(gnss, 1, &p, &status, &ok, NULL) < 0 || status) {
		say("setCallback failed (status %d)", status);
		return 1;
	}
	say("setCallback: %s", ok & 0xff ? "true" : "false");

	memset(&p, 0, sizeof(p));
	p_cstr(&p, GNSS_DESC);
	p_u8(&p, 0);		/* GnssPositionMode STANDALONE */
	p_u32(&p, 0);		/* GnssPositionRecurrence PERIODIC */
	p_u32(&p, 1000);	/* minIntervalMs */
	p_u32(&p, 0);		/* preferredAccuracyMeters */
	p_u32(&p, 0);		/* preferredTimeMs */
	if (call(gnss, 8, &p, &status, &ok, NULL) < 0 || status) {
		say("setPositionMode failed (status %d)", status);
		return 1;
	}
	say("setPositionMode: %s", ok & 0xff ? "true" : "false");

	memset(&p, 0, sizeof(p));
	p_cstr(&p, GNSS_DESC);
	if (call(gnss, 2, &p, &status, &ok, NULL) < 0 || status) {
		say("start failed (status %d)", status);
		return 1;
	}
	say("start: %s; serving callbacks", ok & 0xff ? "true" : "false");

	{
		uint32_t c = BC_ENTER_LOOPER;
		bwrite(&c, sizeof(c));
	}
	{
		struct sigaction sa = { .sa_handler = on_alarm };	/* no SA_RESTART */

		sigaction(SIGALRM, &sa, NULL);
		alarm(30);
	}
	return handle_input(false, NULL) < 0 ? 1 : 0;
}
