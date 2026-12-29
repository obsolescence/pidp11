/* pdp11_ii.c: ISI / ANTS PDP-11 IMP interface (ARPANET 1822 local host)

   The IMP interface used by ELF-I at USC-ISI ("ISI variant of ANTS
   interface", "BOB PARKER SPECIAL") and, with end pointers instead of
   byte counts, the University of Illinois ANTS interface.  Register
   layout and bits are those of ELF's $NETHW macro
   (voimac.m11[tmp,tvr]114) as used by ELFNIO (elfnio.o11[tmp,tvr]114).

   Written for the TENEX zoo ELF bring-up, 2026.  Same licence as simh.

   Registers (base 164000, vectors 170 input / 174 output):

   +0  SPI   input start pointer; advances as words are stored
   +2  BCI   ISI: input byte count, writing it starts a read
             ANTS: input end pointer, writing it starts a read
   +4  S1I   100000 IMP error (IMP ready dropped; cleared by reset)
             040000 NXM   010000 BC=0   004000 busy   000400 end of msg
             000200 input buffer full (data waiting)  000100 int enable
             000020 no byte swap   000006 memory extension (ISI)
   +6  S2I   002000 test incr  001000 lock  000400 loop out->in
             000200 IMP master ready (r/o)  000001 scope sync
   +10 SPO   output start pointer
   +12 BCO   ISI: output byte count, writing it starts a write
             ANTS: output end pointer (address of last word)
   +14 S1O   040000 NXM  010000 BC=0  004000 busy  000200 done
             000100 int enable  000020 no swap  000006 memex  000001 dis EOM
   +16 S2O   000400 interface reset (pulse)  000001 host master ready

   Host side of the link: the "IMP host interface over UDP" protocol of
   simh's H316 IMP (h316_hi.c, h316_udp.c): each datagram is
   magic 'H316', sequence, count, then count 16-bit words; the first word
   is a flag word, PFLG_FINAL (last piece of a message) and PFLG_READY
   (sender's ready line).  A one-word datagram only carries the ready line.
   One PDP-11 word is one IMP word; with NOSWAP clear the bytes are swapped.
*/

#include "pdp11_defs.h"
#include "sim_tmxr.h"

#define IOLN_II         020
#define II_MAXW         4096            /* longest datagram, words */
#define II_FIFO         65536           /* input fifo, words */

#define PFLG_FINAL      00001
#define PFLG_READY      00002

/* S1I / S1O */
#define S1_IMPERR       0100000
#define S1_NXM          0040000
#define S1_BC0          0010000
#define S1_BUSY         0004000
#define S1I_EOM         0000400
#define S1I_BUFUL       0000200
#define S1O_DONE        0000200
#define S1_IE           0000100
#define S1_NOSWAP       0000020
#define S1_MEMEX        0000006
#define S1O_DISEOM      0000001
#define S1I_RW          (S1_IE|S1_NOSWAP|S1_MEMEX)
#define S1O_RW          (S1_IE|S1_NOSWAP|S1_MEMEX|S1O_DISEOM)
/* S2I */
#define S2I_TSTINC      0002000
#define S2I_LOCK        0001000
#define S2I_LOOP        0000400
#define S2I_IMPRDY      0000200
#define S2I_SCOSYN      0000001
#define S2I_RW          (S2I_TSTINC|S2I_LOCK|S2I_LOOP|S2I_SCOSYN)
/* S2O */
#define S2O_RESET       0000400
#define S2O_HOSRDY      0000001

#define DBG_REG         0001
#define DBG_PKT         0002
#define DBG_DAT         0004
#define DBG_INT         0010
#define DBG_RDY         0020

extern t_int_reqs int_req[IPL_HLVL];

t_stat ii_rd (int32 *data, int32 PA, int32 access);
t_stat ii_wr (int32 data, int32 PA, int32 access);
t_stat ii_svc (UNIT *uptr);
t_stat ii_reset (DEVICE *dptr);
t_stat ii_attach (UNIT *uptr, CONST char *cptr);
t_stat ii_detach (UNIT *uptr);
t_stat ii_set_ants (UNIT *uptr, int32 val, CONST char *cptr, void *desc);
t_stat ii_show_type (FILE *st, UNIT *uptr, int32 val, CONST void *desc);
const char *ii_description (DEVICE *dptr);

static uint16 spi, bci, s1i, s2i, spo, bco, s1o, s2o;
static int32 ii_ants = 0;               /* 0 = ISI byte counts, 1 = ANTS end pointers */
static int32 imp_ready = 0;             /* IMP master ready, as last heard */
static int32 hr_sent = -1;              /* host ready as last sent */
static int32 hr_tmo = 3000;             /* host ready hold time, ms (0 = forever) */
static int32 hr_left = 0;               /* ms until host ready drops */
static int32 tick = 0, idle_ms = 0;
static int32 poll_us = 500;             /* service interval while busy */
static int32 idle_us = 10000;           /* service interval while quiet */
static int32 busy_us = 200000;          /* stay at poll_us this long after activity */
static int32 busy_left = 0;             /* us left of that */
static int32 sched_us = 500;            /* the interval last scheduled */
static uint32 rx_msgs, tx_msgs, rx_pkts;
static int32 rx_skip = 0;               /* discard to end of message after reset */
static int32 rx_mid = 0;                /* part of current message delivered */
/* input fifo: words and end-of-message marks */
static uint16 fifo[II_FIFO];
static uint8 fifo_eom[II_FIFO];
static uint32 fifo_h, fifo_t;           /* head (next out), tail (next in) */
#define FIFO_N          ((fifo_t - fifo_h) & (II_FIFO - 1))

/* UDP link (same framing as H316/h316_udp.c) */
#define MAGIC   ((uint32) (((((('H' << 8) | '3') << 8) | '1') << 8) | '6'))
typedef struct { uint32 magic, sequence; uint16 count; uint16 data[II_MAXW]; } II_PKT;
#define II_HDR (2*sizeof(uint32) + sizeof(uint16))
static uint32 txseq;
static TMLN ii_ln[1] = { {0} };
static TMXR ii_tmxr = { 1, NULL, 0, ii_ln };
static char ii_peer[256];

/* UNIT_IDLE: the CPU may sleep in a WAIT while this unit is the next event */
UNIT ii_unit = { UDATA (&ii_svc, UNIT_ATTABLE|UNIT_IDLE, 0) };

REG ii_reg[] = {
    { ORDATAD (SPI, spi, 16, "input start pointer") },
    { ORDATAD (BCI, bci, 16, "input byte count / end pointer") },
    { ORDATAD (S1I, s1i, 16, "input status 1") },
    { ORDATAD (S2I, s2i, 16, "input status 2") },
    { ORDATAD (SPO, spo, 16, "output start pointer") },
    { ORDATAD (BCO, bco, 16, "output byte count / end pointer") },
    { ORDATAD (S1O, s1o, 16, "output status 1") },
    { ORDATAD (S2O, s2o, 16, "output status 2") },
    { FLDATAD (IMPRDY, imp_ready, 0, "IMP ready as last heard") },
    { DRDATAD (HRTMO, hr_tmo, 16, "host ready hold time, ms (0 = forever)") },
    { DRDATAD (POLL, poll_us, 32, "service interval while busy, us") },
    { DRDATAD (IDLEPOLL, idle_us, 32, "service interval while quiet, us") },
    { DRDATAD (BUSYTIME, busy_us, 32, "busy for this long after activity, us") },
    { DRDATAD (RXMSGS, rx_msgs, 32, "messages delivered to host"), REG_RO },
    { DRDATAD (TXMSGS, tx_msgs, 32, "messages sent to IMP"), REG_RO },
    { DRDATAD (RXPKTS, rx_pkts, 32, "datagrams received"), REG_RO },
    { DRDATAD (FIFO, fifo_t, 32, "fifo tail"), REG_HRO },
    { NULL }
    };

MTAB ii_mod[] = {
    { MTAB_XTD|MTAB_VDV, 1, NULL, "ANTS", &ii_set_ants, NULL, NULL, "end-pointer (ANTS) interface" },
    { MTAB_XTD|MTAB_VDV, 0, NULL, "ISI", &ii_set_ants, NULL, NULL, "byte-count (ISI) interface" },
    { MTAB_XTD|MTAB_VDV, 0, "TYPE", NULL, NULL, &ii_show_type, NULL, "interface type" },
    { MTAB_XTD|MTAB_VDV|MTAB_VALR, 020, "ADDRESS", "ADDRESS", &set_addr, &show_addr, NULL, "Unibus address" },
    { MTAB_XTD|MTAB_VDV|MTAB_VALR, 0, "VECTOR", "VECTOR", &set_vec, &show_vec, NULL, "Interrupt vector" },
    { 0 }
    };

DIB ii_dib = {
    IOPAGEBASE + 004000, IOLN_II, &ii_rd, &ii_wr,
    2, IVCL (IIRX), 0170, { NULL }
    };

DEBTAB ii_debug[] = {
    { "REG", DBG_REG, "register accesses" },
    { "PKT", DBG_PKT, "messages and datagrams" },
    { "DAT", DBG_DAT, "message words" },
    { "INT", DBG_INT, "interrupts" },
    { "RDY", DBG_RDY, "ready lines" },
    { 0 }
    };

DEVICE ii_dev = {
    "II", &ii_unit, ii_reg, ii_mod,
    1, 8, 16, 1, 8, 16,
    NULL, NULL, &ii_reset,
    NULL, &ii_attach, &ii_detach,
    &ii_dib, DEV_DISABLE | DEV_DIS | DEV_UBUS | DEV_DEBUG | DEV_MUX,
    0, ii_debug, NULL, NULL, NULL, NULL, NULL,
    &ii_description
    };

const char *ii_description (DEVICE *dptr)
{
return "ISI/ANTS IMP interface (1822 host, H316 UDP link)";
}

t_stat ii_set_ants (UNIT *uptr, int32 val, CONST char *cptr, void *desc)
{
ii_ants = val;
return SCPE_OK;
}

t_stat ii_show_type (FILE *st, UNIT *uptr, int32 val, CONST void *desc)
{
fprintf (st, ii_ants ? "ANTS (end pointers)" : "ISI (byte counts)");
return SCPE_OK;
}

static void set_rx_int (void)
{
if (s1i & S1_IE) {
    sim_debug (DBG_INT, &ii_dev, "input interrupt\n");
    SET_INT (IIRX);
    }
}

static void set_tx_int (void)
{
if (s1o & S1_IE) {
    sim_debug (DBG_INT, &ii_dev, "output interrupt\n");
    SET_INT (IITX);
    }
}

static void udp_out (uint16 *w, int32 n)
{
II_PKT pkt;
int32 i;
if (!(ii_unit.flags & UNIT_ATT) || !sim_is_running)
    return;                             /* (tmxr loops when not running) */
pkt.magic = htonl (MAGIC);
pkt.sequence = htonl (txseq++);
pkt.count = htons ((uint16) n);
for (i = 0; i < n; i++)
    pkt.data[i] = htons (w[i]);
tmxr_put_packet_ln (&ii_ln[0], (const uint8 *) &pkt, II_HDR + n * 2);
tmxr_poll_tx (&ii_tmxr);
}

static int32 host_ready (void)
{
return (s2o & S2O_HOSRDY) != 0;
}

static void send_ready (void)
{
uint16 f = host_ready () ? PFLG_READY : 0;
udp_out (&f, 1);
if (hr_sent != host_ready ())
    sim_debug (DBG_RDY, &ii_dev, "host ready %s\n", host_ready () ? "up" : "down");
hr_sent = host_ready ();
idle_ms = 0;
}

static void fifo_put (uint16 w, int32 eom)
{
if (FIFO_N == II_FIFO - 1)
    return;                             /* overrun: drop */
fifo[fifo_t] = w;
fifo_eom[fifo_t] = (uint8) eom;
fifo_t = (fifo_t + 1) & (II_FIFO - 1);
}

static void set_imp_ready (int32 r)
{
if (imp_ready && !r) {
    s1i |= S1_IMPERR;                   /* interface remembers the drop */
    sim_debug (DBG_RDY, &ii_dev, "IMP ready dropped\n");
    }
if (!imp_ready && r)
    sim_debug (DBG_RDY, &ii_dev, "IMP ready up\n");
imp_ready = r;
}

/* read datagrams from the IMP into the fifo */
/* something happened: poll fast for a while; and soon, if now slow */
static void ii_busy (void)
{
busy_left = busy_us;
if ((ii_unit.flags & UNIT_ATT) && sched_us > poll_us) {
    sim_cancel (&ii_unit);
    sched_us = poll_us;
    sim_activate_after (&ii_unit, sched_us);
    }
}

static void ii_poll_rx (void)
{
const uint8 *pbuf;
size_t sz;
II_PKT pkt;
int32 n, i;

if (!(ii_unit.flags & UNIT_ATT))
    return;
for (;;) {
    ii_ln[0].rcve = TRUE;
    tmxr_poll_rx (&ii_tmxr);
    if (tmxr_get_packet_ln (&ii_ln[0], &pbuf, &sz) != SCPE_OK || pbuf == NULL)
        break;
    if (sz < II_HDR || sz > sizeof pkt)
        continue;
    memcpy (&pkt, pbuf, sz);
    if (ntohl (pkt.magic) != MAGIC)
        continue;
    n = ntohs (pkt.count);
    if ((size_t) (II_HDR + n * 2) != sz || n < 1)
        continue;
    rx_pkts++;
    busy_left = busy_us;
    for (i = 0; i < n; i++)
        pkt.data[i] = ntohs (pkt.data[i]);
    set_imp_ready ((pkt.data[0] & PFLG_READY) != 0);
    if (n == 1)
        continue;
    sim_debug (DBG_PKT, &ii_dev, "from IMP: %d words%s, leader %06o %06o\n",
               n - 1, (pkt.data[0] & PFLG_FINAL) ? " (end)" : "",
               pkt.data[1], n > 2 ? pkt.data[2] : 0);
    if (!host_ready ())                 /* a host that is down takes nothing */
        continue;
    for (i = 1; i < n; i++)
        fifo_put (pkt.data[i], (i == n - 1) && (pkt.data[0] & PFLG_FINAL));
    }
}

static uint32 ext (uint16 s1)
{
return ((uint32) (s1 & S1_MEMEX)) << 15;
}

static uint16 swab16 (uint16 w, uint16 s1)
{
return (s1 & S1_NOSWAP) ? w : (uint16) ((w >> 8) | (w << 8));
}

/* input DMA: move fifo words into memory */
static void ii_do_input (void)
{
int32 left;
uint16 w;

if (!(s1i & S1_BUSY) || (s2i & S2I_LOCK))
    return;
while (FIFO_N > 0) {
    if (rx_skip) {                      /* rest of a message cut off by a reset */
        if (fifo_eom[fifo_h])
            rx_skip = 0;
        fifo_h = (fifo_h + 1) & (II_FIFO - 1);
        continue;
        }
    left = ii_ants ? (int32) ((uint16) (bci - spi)) + 2 : (int32) bci;
    if (left <= 0) {
        s1i = (s1i & ~S1_BUSY) | S1_BC0;
        set_rx_int ();
        return;
        }
    w = swab16 (fifo[fifo_h], s1i);
    if (Map_WriteW (ext (s1i) | spi, 2, &w)) {
        s1i = (s1i & ~S1_BUSY) | S1_NXM;
        set_rx_int ();
        return;
        }
    sim_debug (DBG_DAT, &ii_dev, "in  %06o: %06o\n", spi, w);
    spi += 2;
    if (!ii_ants)
        bci -= 2;
    rx_mid = 1;
    if (fifo_eom[fifo_h]) {
        fifo_h = (fifo_h + 1) & (II_FIFO - 1);
        s1i = (s1i & ~S1_BUSY) | S1I_EOM;
        rx_mid = 0;
        rx_msgs++;
        sim_debug (DBG_PKT, &ii_dev, "message to host ends at %06o\n", spi);
        set_rx_int ();
        return;
        }
    fifo_h = (fifo_h + 1) & (II_FIFO - 1);
    }
left = ii_ants ? (int32) ((uint16) (bci - spi)) + 2 : (int32) bci;
if (left <= 0) {
    s1i = (s1i & ~S1_BUSY) | S1_BC0;
    set_rx_int ();
    }
}

/* output DMA: one transfer, sent as one datagram */
static void ii_do_output (void)
{
static uint16 buf[II_MAXW + 1];
int32 n, i;
uint16 w;

if (!(s1o & S1_BUSY))
    return;
if (!imp_ready && !(s2i & S2I_LOOP))    /* the IMP takes no bits: wait */
    return;
n = ii_ants ? (((int32) (uint16) (bco - spo)) + 2) / 2 : ((int32) bco + 1) / 2;
if (n > II_MAXW)
    n = II_MAXW;
for (i = 0; i < n; i++) {
    if (Map_ReadW (ext (s1o) | ((spo + 2 * i) & 0177777), 2, &w)) {
        s1o = (s1o & ~S1_BUSY) | S1_NXM;
        set_tx_int ();
        return;
        }
    buf[i + 1] = swab16 (w, s1o);
    }
spo += 2 * n;
if (!ii_ants)
    bco = 0;
buf[0] = ((s1o & S1O_DISEOM) ? 0 : PFLG_FINAL) | (host_ready () ? PFLG_READY : 0);
sim_debug (DBG_PKT, &ii_dev, "to IMP: %d words%s, leader %06o %06o\n",
           n, (buf[0] & PFLG_FINAL) ? " (end)" : "", buf[1], n > 1 ? buf[2] : 0);
for (i = 0; i < n; i++)
    sim_debug (DBG_DAT, &ii_dev, "out %06o\n", buf[i + 1]);
if (s2i & S2I_LOOP) {
    for (i = 0; i < n; i++)
        fifo_put (buf[i + 1], (i == n - 1) && (buf[0] & PFLG_FINAL));
    }
else {
    udp_out (buf, n + 1);
    hr_sent = host_ready ();
    idle_ms = 0;
    }
if (buf[0] & PFLG_FINAL)
    tx_msgs++;
s1o = (s1o & ~S1_BUSY) | S1O_DONE | S1_BC0;
busy_left = busy_us;
set_tx_int ();
}

t_stat ii_svc (UNIT *uptr)
{
int32 ms;

tick += sched_us;
ms = tick / 1000;
tick %= 1000;
ii_poll_rx ();
ii_do_output ();
ii_do_input ();
if (ms) {
    if (host_ready () && hr_tmo > 0) {
        hr_left -= ms;
        if (hr_left <= 0)
            s2o &= ~S2O_HOSRDY;         /* host ready times out */
        }
    idle_ms += ms;
    if (hr_sent != host_ready () || idle_ms >= 1000)
        send_ready ();
    }
/* poll fast while things happen; otherwise slowly, so that the CPU's idle
   detection can sleep in ELF's WAIT loop (with 500 us it never could) */
if ((s1o & S1_BUSY) || FIFO_N)
    busy_left = busy_us;
sched_us = (busy_left > 0) ? poll_us : idle_us;
busy_left -= sched_us;
sim_activate_after (uptr, sched_us);
return SCPE_OK;
}

static void ii_ifreset (void)
{
s1i &= S1I_RW;
s1o &= S1O_RW;
s1i &= ~S1_IMPERR;
CLR_INT (IIRX);
CLR_INT (IITX);
if (rx_mid)
    rx_skip = 1;
rx_mid = 0;
}

t_stat ii_rd (int32 *data, int32 PA, int32 access)
{
switch ((PA >> 1) & 07) {
case 0: *data = spi; break;
case 1: *data = bci; break;
case 2: *data = s1i | (FIFO_N ? S1I_BUFUL : 0); break;
case 3: *data = (s2i & S2I_RW) | (imp_ready ? S2I_IMPRDY : 0); break;
case 4: *data = spo; break;
case 5: *data = bco; break;
case 6: *data = s1o; break;
case 7: *data = s2o & S2O_HOSRDY; break;
    }
sim_debug (DBG_REG, &ii_dev, "read  %06o = %06o\n", 0164000 + (PA & 016), *data);
return SCPE_OK;
}

t_stat ii_wr (int32 data, int32 PA, int32 access)
{
int32 r = (PA >> 1) & 07;
uint16 old;

switch (r) {                            /* byte writes merge */
case 0: old = spi; break;  case 1: old = bci; break;
case 2: old = s1i; break;  case 3: old = s2i; break;
case 4: old = spo; break;  case 5: old = bco; break;
case 6: old = s1o; break;  default: old = s2o; break;
    }
if (access == WRITEB)
    data = (PA & 1) ? ((data & 0377) << 8) | (old & 0377) : (old & 0177400) | (data & 0377);
sim_debug (DBG_REG, &ii_dev, "write %06o = %06o\n", 0164000 + (PA & 016), data);
switch (r) {
case 0: spi = data; break;
case 1:
    bci = data;
    s1i = (s1i & ~(S1I_EOM|S1_BC0|S1_NXM)) | S1_BUSY;
    CLR_INT (IIRX);
    ii_do_input ();
    ii_busy ();
    break;
case 2:
    s1i = (s1i & ~S1I_RW) | (data & S1I_RW);
    if (!(s1i & S1_IE))
        CLR_INT (IIRX);
    break;
case 3: s2i = data & S2I_RW; break;
case 4: spo = data; break;
case 5:
    bco = data;
    s1o = (s1o & ~(S1O_DONE|S1_BC0|S1_NXM)) | S1_BUSY;
    CLR_INT (IITX);
    ii_busy ();
    break;
case 6:
    s1o = (s1o & ~S1O_RW) | (data & S1O_RW);
    if (!(s1o & S1_IE))
        CLR_INT (IITX);
    break;
case 7:
    if (data & S2O_RESET)
        ii_ifreset ();
    if (data & S2O_HOSRDY)
        hr_left = hr_tmo;
    s2o = data & S2O_HOSRDY;
    if (hr_sent != host_ready ())
        send_ready ();
    break;
    }
return SCPE_OK;
}

t_stat ii_reset (DEVICE *dptr)
{
spi = bci = spo = bco = 0;
s1i = s1o = s2i = s2o = 0;
rx_mid = rx_skip = 0;
CLR_INT (IIRX);
CLR_INT (IITX);
if (ii_unit.flags & UNIT_ATT) {
    hr_sent = -1;
    sched_us = poll_us;
    busy_left = busy_us;
    sim_activate_after (&ii_unit, poll_us);
    }
else
    sim_cancel (&ii_unit);
return SCPE_OK;
}

/* attach II <local port>:<remote host>:<remote port>, as for the H316 hi */
t_stat ii_attach (UNIT *uptr, CONST char *cptr)
{
char lport[64], host[64], port[16], info[512];
char *end;
long lp;
t_stat r;

lp = strtol (cptr, &end, 10);
if (*end != ':' || lp <= 0)
    return sim_messagef (SCPE_ARG, "attach II localport:remotehost:remoteport\n");
snprintf (lport, sizeof lport, "%ld", lp);
if (sim_parse_addr (end + 1, host, sizeof host, "localhost", port, sizeof port, NULL, NULL))
    return SCPE_ARG;
snprintf (ii_peer, sizeof ii_peer, "%s:%s", host, port);
snprintf (info, sizeof info, "Buffer=%d,Line=0,%s,UDP,Connect=%s", (int) (sizeof (II_PKT) + 4), lport, ii_peer);
r = tmxr_open_master (&ii_tmxr, info);
if (r != SCPE_OK)
    return r;
ii_tmxr.uptr = uptr;
ii_tmxr.last_poll_time = 1;
tmxr_poll_conn (&ii_tmxr);
uptr->filename = (char *) calloc (strlen (cptr) + 1, 1);
strcpy (uptr->filename, cptr);
uptr->flags |= UNIT_ATT;
fifo_h = fifo_t = 0;
imp_ready = 0;
hr_sent = -1;                           /* service sends the ready line */
sched_us = poll_us;
busy_left = busy_us;
sim_activate_after (uptr, poll_us);
return SCPE_OK;
}

t_stat ii_detach (UNIT *uptr)
{
if (!(uptr->flags & UNIT_ATT))
    return SCPE_OK;
s2o &= ~S2O_HOSRDY;
send_ready ();
sim_cancel (uptr);
tmxr_detach_ln (&ii_ln[0]);
tmxr_close_master (&ii_tmxr);
free (uptr->filename);
uptr->filename = NULL;
uptr->flags &= ~UNIT_ATT;
imp_ready = 0;
return SCPE_OK;
}
