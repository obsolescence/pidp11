/* pdp11_imp.c: Advanced Computer Communications LH-DH/11 IMP interface
 *
 * Copyright (c) 2026, John D. Bruner   All Rights Reserved
 * Copyright (c) 2018-2020, Richard Cornwell based on code provided by
 *       Lars Brinkhoff and Danny Gasparovski.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the "Software"),
 * to deal in the Software without restriction, including without limitation
 * the rights to use, copy, modify, merge, publish, distribute, sublicense,
 * and/or sell copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
 * RICHARD CORNWELL OR JOHN D. BRUNER BE LIABLE FOR ANY CLAIM, DAMAGES OR
 * OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
 * ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
 * OTHER DEALINGS IN THE SOFTWARE.
 *
 * This emulates the ACC LH-DH/11 interface to an ARPANET (NCP) IMP
 */

#include "pdp11_defs.h"
#include "h316_imp.h"

#ifndef _countof
#define _countof(x) (sizeof (x) / sizeof (*(x)))
#endif

/* LH-DH/11 IMP interface */
#define IOBA_IMP (IOPAGEBASE + 07600)
#define IOLN_IMP  020
#define VEC_IMP   0270

uint16 imp_icsr;        /* Input CSR  017767600 */
BITFIELD imp_icsr_bits[] = {
/*#define CSR_GO  0000001  /* Go transfer */
    BIT(GO),
#define CSR_RST   0000002  /* Reset interface */
    BIT(RST),
#define CSR_HRC   0000004  /* Host Ready Relay Control */
    BIT(HRC),
#define CSR_SE    0000010  /* Store enable */
    BIT(SE),
#define CSR_UBA   0000060  /* Unibus upper address */
    BITF(UBA,2),
/*#define CSR_IE  0000100  /* Interrupt enable */
    BIT(IE),
#define CSR_RDY   0000200  /* Device ready */
    BIT(RDY),
#define CSR_IBF   0000400  /* Input Buffer full */
    BIT(IBF),
#define CSR_MRE   0001000  /* Master error */
    BIT(MRE),
#define CSR_INR   0002000  /* IMP not ready */
    BIT(INR),
#define CSR_HR    0004000  /* Host Ready */
    BIT(HR),
/*                0010000  /* unused */
    BITNC,
#define CSR_EOM   0020000  /* End of Message */
    BIT(EOM),
#define CSR_NXM   0040000  /* Non existent memory */
    BIT(NXM),
/*#define CSR_ERR 0100000  /* Error present */
    BIT(ERR),
    ENDBITS
};

uint16 imp_idb;         /* Input data buffer   017767602 */

uint16 imp_iba;         /* Input Bus Address   017767604 */

uint16 imp_iwcnt;       /* Input Word Count    017767606 */

uint16 imp_ocsr;        /* Output CSR  0177676010 */
BITFIELD imp_ocsr_bits[] = {
/*#define CSR_GO  0000001  /* Go transfer */
    BIT(GO),
/*#define CSR_RST 0000002  /* Reset interface */
    BIT(RST),
#define CSR_ELB   0000004  /* Send EOM indication to IMP */
    BIT(ELB),
#define CSR_BB    0000010  /* Bus Back */
    BIT(BB),
/*#define CSR_UBA 0000060  /* Unibus upper address */
    BITF(UBA,2),
/*#define CSR_IE  0000100  /* Interrupt enable */
    BIT(IE),
/*#define CSR_RDY 0000200  /* Device ready */
    BIT(RDY),
#define CSR_OBE   0000400  /* Output Buffer Empty */
    BIT(OBE),
/*#define CSR_MRE 0001000  /* Master error */
    BIT(MRE),
/*                0002000  /* unused */
    BITNC,
/*                0004000  /* unused */
    BITNC,
/*                0010000  /* unused */
    BITNC,
#define CSR_WCZ   0020000  /* Output Word Count 0 */
    BIT(WCZ),
/*#define CSR_NXM 0040000  /* Non existant memory */
    BIT(NXM),
/*#define CSR_ERR 0100000  /* Error present */
    BIT(ERR),
    ENDBITS
};

uint16 imp_odb;         /* Output data buffer  017767612 */

uint16 imp_oba;         /* Output Bus Address  017767614 */

uint16 imp_owcnt;       /* Output Word Count   017767616 */

/*
 * Host/front-end (DMA) status
 */
BITFIELD imp_host_bits[] = {
#define HOST_IDMA 0000001 /* input DMA in progress */
    BIT(IDMA),
#define HOST_ODMA 0000002 /* output DMA in progress */
    BIT(ODMA),
    ENDBITS
};

#define STATUS  u3      /* front end (host) status */

/*
 * DEVICE and UNIT routines (front end)
 */
t_stat      imp_wr(int32 data, int32 addr, int32 access);
t_stat      imp_rd(int32 *data, int32 addr, int32 access);
t_stat      imp_srv(UNIT *);
t_stat      imp_reset(DEVICE *dptr);
t_stat      imp_attach(UNIT *uptr, CONST char *cptr);
t_stat      imp_detach(UNIT *uptr);
t_stat      imp_help(FILE *st, DEVICE *dptr, UNIT *uptr, int32 flag, CONST char *cptr);
CONST char  *imp_description(DEVICE *dptr);

/*
 * IMP interface routines (back end)
 */
void        imp_reset_send(UNIT *uptr);
void        imp_reset_receive(UNIT *uptr);
void        imp_set_host_ready(UNIT *uptr, t_bool is_ready);
void        imp_set_bus_back(UNIT *uptr, t_bool bus_back);
uint16      imp_get_status(UNIT *uptr);
t_bool      imp_receive(UNIT *uptr, uint16 *word, t_bool *is_last);
t_bool      imp_send(UNIT *uptr, uint16 word, t_bool is_last);
int32       imp_poll_interval(UNIT *uptr);
void        imp_update_csrs(UNIT *uptr);
void        imp_poll_ready(UNIT *uptr);

#define IMP_DRV up7     /* current IMP back end driver */

UNIT imp_unit[] = {
    { UDATA(imp_srv,     UNIT_IDLE+UNIT_ATTABLE, 0) }   /* 0 */
};

DIB imp_dib = {
    IOBA_IMP, 
    IOLN_IMP, 
    imp_rd, 
    imp_wr, 
    2,
    IVCL(IMPRX),
    VEC_IMP,
    { },
    IOLN_IMP
};

MTAB imp_mod[] = {
    { MTAB_XTD|MTAB_VDV|MTAB_VALR, 0, "ADDR", "ADDR",  set_addr, show_addr,
      NULL, "address of IMP11" },
    { MTAB_XTD|MTAB_VDV|MTAB_VALR, 0, "VECT", "VECT",  set_vec, show_vec,
      NULL, "vect of IMP11" },
    { 0 }
    };

/* Simulator debug controls */
DEBTAB imp_debug[] = {
#define DEBUG_REG       0x0000001
    { "REG", DEBUG_REG, "Show device register activity" },
#define DEBUG_DMA       0x0000002
    { "DMA", DEBUG_DMA, "Show DMA activity" },
#define DEBUG_IMP       0x0000004
    { "IMP", DEBUG_IMP, "Show IMP interactions" },
    { NULL, 0 }
};

REG imp_reg[] = {
    { ORDATADF(ICSR, imp_icsr, 16, "input control/status", imp_icsr_bits) },
    { ORDATAD(IDB, imp_idb, 16, "input data buffer") },
    { ORDATAD(IBA, imp_iba, 16, "input bus address") },
    { ORDATAD(IWC, imp_iwcnt, 16, "input word count") },
    { ORDATADF(OCSR, imp_ocsr, 16, "output control/status", imp_ocsr_bits) },
    { ORDATAD(ODB, imp_odb, 16, "output data buffer") },
    { ORDATAD(OBA, imp_oba, 16, "output bus address") },
    { ORDATAD(OWC, imp_owcnt, 16, "output word count") },
#ifdef notdef
    // TODO: implement this
    { SAVEDATA(DATA, imp_data) },
#endif
    { 0 }
};

DEVICE imp_dev = {
    "IMP", imp_unit, imp_reg, imp_mod,
    _countof(imp_unit), 8, 0, 1, 8, 36,
    NULL, NULL, imp_reset, NULL, imp_attach, imp_detach,
    &imp_dib, DEV_DISABLE | DEV_UBUS | DEV_QBUS | DEV_DIS | DEV_DEBUG, 0, imp_debug,
    NULL, NULL, imp_help, NULL, NULL, imp_description
};

/*
 * imp_wr - write to device register
 */
t_stat
imp_wr(int32 data, int32 addr, int32 access)
{
    UNIT *uptr = imp_unit;
    DEVICE *dptr = find_dev_from_unit(uptr);

    sim_debug(DEBUG_REG, dptr, "write %08o %06o %o\n",
              addr, data, access);

    switch (addr & 016) {
    case 000:     /* Input CSR */
        if (access == WRITEB) {
            if (addr & 1)
                data = data | (imp_icsr & 0377);
            else
                data = (imp_icsr & 0177400) | data;
        }
        if (data & CSR_RST) {
            /* reset - clear registers, discard any pending receive data */
            imp_reset_receive(uptr);
            imp_icsr |= CSR_RDY;
            imp_icsr &= ~CSR_EOM;
            imp_iba = 0;
            imp_iwcnt = 0;
            CLR_INT(IMPRX);
        }
        data &= (CSR_GO|CSR_RST|CSR_UBA|CSR_IE|CSR_HRC|CSR_SE);
        imp_icsr &= ~(CSR_GO|CSR_RST|CSR_UBA|CSR_IE|CSR_HRC|CSR_SE|CSR_ERR|
                      CSR_HR|CSR_NXM|CSR_MRE);
        imp_icsr |= data & ~(CSR_RST|CSR_GO);
        if (data & CSR_HRC) {
            imp_set_host_ready(uptr, TRUE);
            imp_icsr |= CSR_HR;
        } else
            imp_set_host_ready(uptr, FALSE);
        if (data & CSR_GO) {
            imp_icsr &= ~(CSR_RDY|CSR_EOM);
            uptr->STATUS |= HOST_IDMA;
            CLR_INT(IMPRX);
        }
        sim_debug(DEBUG_REG, dptr, "icsr %06o\n", imp_icsr);
        sim_debug_bits(DEBUG_REG, dptr, imp_icsr_bits, imp_icsr, imp_icsr, 1);
        break;

    case 002:     /* Input Data Buffer */
        /*
         * The ACC LH-DH/11 spec doesn't say whether it is meaningful to
         * write to this register. The use case for doing so is unclear;
         * therefore, writes are ignored.
         */
        break;

    case 004:     /* Input Bus Address */
        /*
         * If DMA is in progress, writes to this register are ignored.
         */
        if (imp_icsr & CSR_RDY) {
            imp_iba = (data & 0177777);
            imp_icsr &= ~CSR_ERR;
        }
        break;

    case 006:     /* Input Word Count */
        /*
         * If DMA is in progress, writes to this register are ignored.
         */
        if (imp_icsr & CSR_RDY)
            imp_iwcnt = (data & 0177777);
        break;

    case 010:     /* Output CSR */
        if (access == WRITEB) {
            if (addr & 1)
                data = data | (imp_ocsr & 0377);
            else
                data = (imp_ocsr & 0177400) | data;
        }
        if (data & CSR_RST) {
            /* reset - clear registers, discard any pending xmit data */
            imp_reset_send(uptr);
            imp_ocsr |= CSR_RDY;
            imp_ocsr &= ~CSR_WCZ;
            imp_oba = 0;
            imp_owcnt = 0;
            CLR_INT(IMPTX);
        }
        data &= (CSR_GO|CSR_RST|CSR_UBA|CSR_IE|CSR_BB|CSR_ELB);
        imp_ocsr &= ~(CSR_GO|CSR_RST|CSR_UBA|CSR_IE|CSR_BB|CSR_ELB|CSR_ERR
                      |CSR_NXM|CSR_MRE);
        imp_ocsr |= data & ~(CSR_RST|CSR_GO);
        imp_set_bus_back(uptr, !!(data & CSR_BB));
        if (data & CSR_GO) {
            imp_ocsr &= ~(CSR_RDY|CSR_WCZ);
            uptr->STATUS |= HOST_ODMA;
            CLR_INT(IMPTX);
        }
        sim_debug(DEBUG_REG, dptr, "ocsr %06o\n", imp_ocsr);
        sim_debug_bits(DEBUG_REG, dptr, imp_ocsr_bits, imp_ocsr, imp_ocsr, 1);
        break;

    case 012:     /* Output Data Buffer */
        /*
         * If DMA is in progress, writes to this register are ignored.
         */
        if (imp_ocsr & CSR_RDY) {
            if (access == WRITEB) {
                if (addr & 1)
                    data = data | (imp_odb & 0377);
                else
                    data = (imp_odb & 0177400) | data;
            }
            imp_odb = data;
            if (imp_send(uptr, imp_odb, (imp_ocsr & CSR_ELB) != 0))
                sim_debug(DEBUG_REG, dptr, "send word %06o\n", imp_odb);
        }
        break;

    case 014:     /* Output Bus Address */
        /*
         * If DMA is in progress, writes to this register are ignored.
         */
        if (imp_ocsr & CSR_RDY) {
            imp_oba = (data & 0177777);
            imp_ocsr &= ~(CSR_ERR);
        }
        break;

    case 016:     /* Output Word Count */
        /*
         * If DMA is in progress, writes to this register are ignored.
         */
        if (imp_ocsr & CSR_RDY)
            imp_owcnt = (data & 0177777);
        break;
    }

    if (uptr->STATUS & (HOST_IDMA|HOST_ODMA))
        sim_activate(uptr, 100);
    return SCPE_OK;
}

/*
 * imp_rd - read from device register
 */
t_stat
imp_rd(int32 *data, int32 addr, int32 access)
{
    UNIT *uptr = imp_unit;
    DEVICE *dptr = find_dev_from_unit(uptr);
    t_bool is_last;

    switch (addr & 016) {
    case 000:     /* Input CSR */
        if (imp_icsr & CSR_INR) {
            imp_poll_ready(uptr);
            imp_update_csrs(uptr);
        }
        *data = imp_icsr;
        *data &= ~(CSR_RST|CSR_GO);     /* ensure these bits always read as 0 */
        break;
    case 002:     /* Input Data Buffer */
        if (imp_icsr & CSR_RDY) {
            /* not doing DMA - read and return one word */
            if (imp_receive(uptr, &imp_idb, &is_last)) {
                sim_debug(DEBUG_REG, dptr, "recv word %06o\n", imp_idb);
                imp_icsr &= ~CSR_EOM;
                imp_icsr |= is_last ? CSR_EOM : 0;
            }
        }
        *data = imp_idb;
        break;

    case 004:     /* Input Bus Address */
        *data = imp_iba;
        break;

    case 006:     /* Input Word Count */
        *data = imp_iwcnt;
        break;

    case 010:     /* Output CSR */
        *data = imp_ocsr;
        *data &= ~(CSR_RST|CSR_GO);     /* ensure these bits always read as 0 */
        break;

    case 012:     /* Output Data Buffer */
        *data = imp_odb;
        break;

    case 014:     /* Output Bus Address */
        *data = imp_oba;
        break;

    case 016:     /* Output Word Count */
        *data = imp_owcnt;
        break;
    }
    sim_debug(DEBUG_REG, dptr, "read %08o %06o %o\n",
              addr, *data, access);
    return SCPE_OK;
}

/* IMP interface service routine */
t_stat
imp_srv(UNIT *uptr)
{
    DEVICE          *dptr = find_dev_from_unit(uptr);
    struct pdp_dib  *dibp = (DIB *)dptr->ctxt;
    t_addr          ba;
    uint16          wd;
    t_bool          is_last;

    if (uptr->STATUS & HOST_ODMA) {
        /*
         * DMA in progress - output next word
         */
        ba = ((imp_ocsr & CSR_UBA) << 12) | imp_oba;
        if (Map_ReadW(ba, 2, &wd) != 0) {
            /* memory read error - terminate with NXM error status */
            imp_ocsr |= CSR_NXM|CSR_ERR;
            uptr->STATUS &= ~HOST_ODMA;
            if (imp_ocsr & CSR_IE)
                SET_INT(IMPTX);
            sim_debug(DEBUG_DMA, dptr, "out dma failed\n");
            return SCPE_OK;
        }

        /* send next word and remember it in the output data buffer register */
        imp_odb = wd;
        if (imp_send(uptr, wd, (imp_owcnt == (uint16)-1) && (imp_ocsr & CSR_ELB))) {
            sim_debug(DEBUG_DMA, dptr, "send %06o %07o %06o %06o\n",
                      wd, ba, imp_owcnt, imp_ocsr);
            /* update bus address and word count */
            imp_oba += 2;
            imp_owcnt++;

            if (imp_oba == 0) {
                /* bus address wrapped - terminate with error */
                imp_ocsr |= CSR_ERR;
                uptr->STATUS &= ~HOST_ODMA;
                if (imp_ocsr & CSR_IE)
                    SET_INT(IMPTX);
                sim_debug(DEBUG_DMA, dptr, "oba overflow\n");
                return SCPE_OK;
            }

            /* if output word count is now 0, terminate with success */
            if (imp_owcnt == 0) {
                imp_ocsr |= CSR_RDY|CSR_WCZ;
                uptr->STATUS &= ~HOST_ODMA;
                if (imp_ocsr & CSR_IE)
                    SET_INT(IMPTX);
            }
        }
    }

    if ((uptr->STATUS & HOST_IDMA) && imp_receive(uptr, &imp_idb, &is_last)) {
        /*
         * DMA in progress and data available - input next word
         */
        ba = ((imp_icsr & CSR_UBA) << 12) | imp_iba;

        if (imp_icsr & CSR_SE) {
            /* store enabled */
            if (Map_WriteW(ba, 2, &imp_idb) != 0) {
                /* memory write error - terminate with NXM error status */
                imp_icsr |= CSR_NXM|CSR_ERR;
                uptr->STATUS &= ~HOST_IDMA;
                if (imp_icsr & CSR_IE)
                    SET_INT(IMPRX);
                sim_debug(DEBUG_DMA, dptr, "in npr failed\n");
                return SCPE_OK;
            }
            sim_debug(DEBUG_DMA, dptr, "recv %06o %07o %06o %06o\n",
                      imp_idb, ba, imp_owcnt, imp_ocsr);

            /* update bus address and word count */
            imp_iba += 2;
            imp_iwcnt++;
            if (imp_iba == 0) {
                /* bus address wrapped - terminate with error */
                imp_icsr |= CSR_ERR;
                uptr->STATUS &= ~HOST_IDMA;
                if (imp_icsr & CSR_IE)
                    SET_INT(IMPRX);
                sim_debug(DEBUG_DMA, dptr, "oba overflow\n");
                return SCPE_OK;
            }
        }
        if (is_last) {
            /* reached end of data - terminate with success */
            imp_icsr |= CSR_EOM|CSR_RDY;
            uptr->STATUS &= ~HOST_IDMA;
            if (imp_icsr & CSR_IE)
                SET_INT(IMPRX);
        } else if (imp_iwcnt == 0) {
            /* input word count is zero - terminate with success */
            imp_icsr |= CSR_RDY;
            uptr->STATUS &= ~HOST_IDMA;
            if (imp_icsr & CSR_IE)
                SET_INT(IMPRX);
        }
    }

    /*
     * If DMA output is active, come back after 100 cycles
     * If DMA input is active, then
     *   If there is data available, come back after 100 cycles
     *   Otherwise, poll for data from the IMP driver
     */
    if ((uptr->STATUS & HOST_ODMA) ||
        ((uptr->STATUS & HOST_IDMA) && (imp_icsr & CSR_IBF)))
        sim_activate(uptr, 100);
    else if (uptr->STATUS & HOST_IDMA)
        sim_activate(uptr, imp_poll_interval(uptr));

    return SCPE_OK;
}

/*
 * IMP "driver"
 *
 * The connection to the IMP is abstracted through this interface.
 * On a real ACC LH-DH/11, the interface is bit-serial, with a
 * handshake clocking each bit. There are four signals:
 *      Ready for Next Bit
 *      Here's Your Next Bit
 *      Last Bit
 *      Data Bit
 * In addition, there are "Master Ready" signals for the Host and IMP
 *
 * The abstracted interface exchanges 16-bit words (in network byte order)
 * in each direction, with an indication of the last word in the sequence.
 *
 * There are currently two IMP drivers:
 *      null - no IMP is present (IMP always not ready)
 *      udp - exchange of messages with H318 simulation via UDP
 */
typedef struct imp_driver IMPDRV;
struct imp_driver {
    t_stat (*attach)(UNIT *uptr, CONST char *cptr);
    t_stat (*detach)(UNIT *uptr);
    void (*reset_send)(UNIT *uptr);
    void (*reset_receive)(UNIT *uptr);
    t_bool (*receive)(UNIT *uptr, uint16 *word, t_bool *is_last);
    t_bool (*transmit)(UNIT *uptr, uint16 word, t_bool is_last);
    int32 (*poll_interval)(UNIT *uptr);
    void (*poll)(UNIT *uptr);
    uint16 status;
};

/* Bits in IMPDRV status */
BITFIELD imp_status_bits[] = {
#define IMPHR   0000001 /* Host ready */
    BIT(HR),
#define IMPIR   0000002 /* IMP ready */
    BIT(IR),
#define IMPERR  0000004 /* (Master ready) error */
    BIT(ERR),
#define IMPBB   0000010 /* Bus-back (loopback) */
    BIT(BB),
#define IMPIBF  0000020 /* Input buffer full (data available) */
    BIT(IBF),
#define IMPOBE  0000040 /* Output buffer empty */
    BIT(OBE),
    ENDBITS
};

/*
 * imp_update_csrs - update IMP state in input and output CSRs
 */
/*SIM_INLINE*/ void
imp_update_csrs(UNIT *uptr)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    DEVICE *dptr = find_dev_from_unit(uptr);
    uint16 imp_status = imp->status;

    imp_icsr &= ~(CSR_INR|CSR_MRE|CSR_IBF);
    imp_icsr |= (imp_status & IMPIBF) ? CSR_IBF : 0;
    imp_icsr |= (imp_status & IMPERR) ? CSR_MRE : 0;
    imp_icsr |= (imp_status & IMPIR) ? 0 : CSR_INR;

    imp_ocsr &= ~(CSR_MRE|CSR_OBE);
    imp_ocsr |= (imp_status & IMPOBE) ? CSR_OBE : 0;
    imp_ocsr |= (imp_status & IMPERR) ? CSR_MRE : 0;

    sim_debug(DEBUG_IMP, dptr, "status %06o  ICSR %06o  OCSR %06o\n",
              imp_status, imp_icsr, imp_ocsr);
    sim_debug_bits(DEBUG_IMP, dptr, imp_status_bits,
                   imp_status, imp_status, 1);
}

/*
 * imp_poll_ready - let the back end poll for a change of the IMP ready line
 *                  (called while the host waits for the IMP, non-DMA only)
 */
void
imp_poll_ready(UNIT *uptr)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;

    if (imp->poll)
        imp->poll(uptr);
}

/*
 * imp_reset_send - reset the transmit side of the IMP interface
 */
void
imp_reset_send(UNIT *uptr)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;

    sim_debug(DEBUG_IMP, dptr, "reset send\n");
    if (imp->reset_send)
        imp->reset_send(uptr);
    imp->status |= IMPOBE;
    imp_update_csrs(uptr);
}

/*
 * imp_reset_receive - reset the receive side of the IMP interface
 */
void
imp_reset_receive(UNIT *uptr)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;

    sim_debug(DEBUG_IMP, dptr, "reset receive\n");
    if (imp->reset_receive)
        imp->reset_receive(uptr);
    imp->status &= ~IMPIBF;
    imp_update_csrs(uptr);
}

/*
 * imp_set_host_ready - set/clear the Host Master Ready signal to the IMP
 */
void
imp_set_host_ready(UNIT *uptr, t_bool is_ready)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;

    sim_debug(DEBUG_IMP, dptr, "set host ready %d\n", is_ready);
    imp->status &= ~IMPHR;
    if (is_ready && (!(imp->status & IMPBB)))
        imp->status |= IMPHR;
    imp_update_csrs(uptr);
}

/*
 * imp_set_bus_back - set/clear the bus back (loopback) interface state
 */
void
imp_set_bus_back(UNIT *uptr, t_bool bus_back)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;

    sim_debug(DEBUG_IMP, dptr, "set bus back %d\n", bus_back);
    if (bus_back != !!(imp->status & IMPBB)) {
        /* bus-back changed - reset any pending input or output */
        imp_reset_send(uptr);
        imp_reset_receive(uptr);
    }
    if (bus_back)
        imp->status |= IMPBB;
    else
        imp->status &= ~IMPBB;
    imp_update_csrs(uptr);
}

/*
 * imp_get_status - get the IMP driver status
 */
uint16
imp_get_status(UNIT *uptr)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;

    return imp->status;
}

/*
 * imp_receive - receive the next word from the IMP
 *
 * Returns the next word (if available) and whether this is the last
 * word of a message.
 *
 * Returns TRUE if data was available; FALSE otherwise
 */
t_bool
imp_receive(UNIT *uptr, uint16 *word, t_bool *is_last)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    t_bool result;

    result = imp->receive(uptr, word, is_last);
    if (result)
        imp_update_csrs(uptr);
    return result;
}

/*
 * imp_send - send the next word to the IMP
 *
 * Also indicates to the IMP if this is the last word of a message
 *
 * Returns TRUE if the data was sent; FALSE otherwise
 */
t_bool
imp_send(UNIT *uptr, uint16 word, t_bool is_last)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    t_bool result;

    result = imp->transmit(uptr, word, is_last);
    if (result)
        imp_update_csrs(uptr);
    return result;
}

/*
 * imp_poll_interval - determine the polling interval to check for new input
 */
int32
imp_poll_interval(UNIT *uptr)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;

    return imp->poll_interval(uptr);
}

/*
 * Null IMP back end (used when not attached to an external IMP)
 *
 * Data only flows in bus-back (loopback) mode, and then only one
 * word at a time between the output and input.
 */
typedef struct {
    IMPDRV      driver;
    uint16      buffer;
    t_bool      is_last;
} IMPNULL;

t_bool
imp_null_receive(UNIT *uptr, uint16 *word, t_bool *is_last)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPNULL *imp_null = (IMPNULL *)imp;

    ASSURE(word != NULL && is_last != NULL);
    if (imp->status & IMPIBF) {
        *word = imp_null->buffer;
        *is_last = imp_null->is_last;
        imp->status &= ~IMPIBF;
        imp->status |= IMPOBE;
        sim_debug(DEBUG_IMP, dptr, "<null> receive %06o %d\n",
                  *word, *is_last);
        return TRUE;
    }
    sim_debug(DEBUG_IMP, dptr, "<null> receive - buffer empty\n");
    return FALSE;
}

t_bool
imp_null_send(UNIT *uptr, uint16 word, t_bool is_last)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPNULL *imp_null = (IMPNULL *)imp;

    if (imp->status & IMPOBE) {
        imp_null->buffer = word;
        imp_null->is_last = is_last;
        imp->status &= ~IMPOBE;
        if (imp->status & IMPBB)
            imp->status |= IMPIBF;
        sim_debug(DEBUG_IMP, dptr, "<null> send %06o %d\n",
                  word, is_last);
        return TRUE;
    }
    sim_debug(DEBUG_IMP, dptr, "<null> send - buffer full\n");
    return FALSE;
}

int32
imp_null_poll_interval(UNIT *uptr)
{
    return 10000;
}

IMPNULL imp_null_data = {
    {
        NULL, NULL,
        NULL, NULL,
        imp_null_receive, imp_null_send,
        imp_null_poll_interval, NULL,
    }
};

/*
 * IMP UDP driver
 *
 * The IMP executes as a separate process (typically in an H316 simulator).
 * IMP-to-Host and Host-to-IMP messages are transported in UDP packets.
 *
 * TODO: This needs to be reconsidered. UDP packets may arrive out of
 * order, multiple times, or not at all, and the code here (and in the
 * H316 IMP simulation) does not handle those conditions. This may work
 * for localhost/loopback connections, but it won't be reliable when
 * the IMP and client are not on the same host.
 *
 * The UDP payload comprises a flags byte followed by the data bytes.
 * The flags byte conveys two bits of status that are communicated by
 * signal lines in a real LH-DH/11 interface:
 *   PFLG_READY - IMP ready (IMP-to-host) or Host read (Host-to-IMP)
 *   PFLG_FINAL - this is a complete message
 *
 * The IMP-to-host or host-to-IMP message is fully contained in one
 * UDP packet. The maximum size of one of these messages is 8159 bits
 * (1020 bytes), which is comfortably within the UDP MTU. Therefore,
 * upon output, the PFLG_FINAL bit is always set, and on input,
 * UDP packets with PFLG_FINAL clear are only used to communicate
 * the ready state (PFLG_READY).
 */

/* flags in UDP_PACKET */
#define PFLG_FINAL 00001                        /* Last-IMP-Bit */
#define PFLG_READY 00002                        /* Host or IMP Ready bit */

/* IMP via UDP back end */
typedef struct {
    IMPDRV      driver;
    int32       link;                   /* link for UDP */
    uint16      sbuffer[MAXDATA];       /* send buffer */
    uint16      rbuffer[MAXDATA];       /* receive buffer */
    uint32      ilen;                   /* input buffer length (bytes) */
    uint32      ipos;                   /* current input buffer position */
    uint32      opos;                   /* next output buffer position */
} IMPUDP;

void
imp_udp_reset_send(UNIT *uptr)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPUDP *imp_udp = (IMPUDP *)imp;

    imp_udp->opos = 0;
}

void
imp_udp_reset_receive(UNIT *uptr)
{
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPUDP *imp_udp = (IMPUDP *)imp;

    imp_udp->ilen = 0;
    imp_udp->ipos = 0;
}

/*
 * The ACC LH-DH/11 (like the Illinois interface) swaps the bytes of each
 * 16-bit word as it passes between the PDP-11 and the IMP side, unless
 * told not to.  The NOSC driver writes its host-host leader in PDP-11
 * byte order and relies on that: the zone 2 leader word 0xB100 (type 0,
 * host 177) must reach the IMP as 0x00B1.
 */
static uint16 imp_swab(uint16 w)
{
    return (uint16) ((w >> 8) | (w << 8));
}

t_bool
imp_udp_receive(UNIT *uptr, uint16 *word, t_bool *is_last)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPUDP *imp_udp = (IMPUDP *)imp;

    ASSURE(word != NULL && is_last != NULL);
    while (imp_udp->ilen <= 0 || imp_udp->ipos >= imp_udp->ilen) {
        int32 count;
        uint16 flags;

        /*
         * No data left in receive buffer
         */
        if (imp->status & IMPBB)
            count = 0;                  /* wait until there is bus-back data */
        else
            count = udp_receive(dptr, imp_udp->link,
                                imp_udp->rbuffer, _countof(imp_udp->rbuffer));
        ASSURE(count <= MAXDATA);
        if (count <= 0) {
            imp->status &= ~IMPIBF;
            return FALSE;
        }
        flags = imp_udp->rbuffer[0];
        sim_debug(DEBUG_IMP, dptr, "udp_receive: count = %d flags = %o\n",
                  count, flags);
        if (flags & PFLG_READY)
            imp->status |= IMPIR;
        else
            imp->status &= ~IMPIR;
        if (flags & PFLG_FINAL) {
            /* PFLG_FINAL indicates this is a complete message */
            imp_udp->ipos = 1;
            imp_udp->ilen = count;
        }
    }

    *word = imp_swab(imp_udp->rbuffer[imp_udp->ipos++]);
    if (imp_udp->ipos == imp_udp->ilen) {
        *is_last = imp_udp->rbuffer[0] & PFLG_FINAL;
        imp->status &= ~IMPIBF;
    } else {
        *is_last = FALSE;
        imp->status |= IMPIBF;
    }
    return TRUE;
}

t_bool
imp_udp_send(UNIT *uptr, uint16 word, t_bool is_last)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPUDP *imp_udp = (IMPUDP *)imp;

    if (imp_udp->opos < _countof(imp_udp->sbuffer)) {
        if (imp_udp->opos == 0)
            imp_udp->sbuffer[imp_udp->opos++] =
              PFLG_FINAL | ((imp->status & IMPHR) ? PFLG_READY : 0);
        imp_udp->sbuffer[imp_udp->opos++] = imp_swab(word);
        if (imp->status & IMPBB) {
            /* bus back - loopback to receive buffer */
            imp_udp->rbuffer[0] = imp_udp->sbuffer[0] & ~(PFLG_FINAL|PFLG_READY);
            imp_udp->rbuffer[0] |= (is_last ? PFLG_FINAL : 0);
            imp_udp->rbuffer[1] = imp_udp->sbuffer[imp_udp->opos - 1];
            imp_udp->ipos = 1;
            imp_udp->ilen = imp_udp->opos;
            imp->status |= IMPIBF;
            imp_udp->opos = 0;
        } else if (is_last) {
            udp_send(dptr, imp_udp->link, imp_udp->sbuffer, imp_udp->opos);
            imp_udp->opos = 0;
        }
        imp->status |= IMPOBE;
        return TRUE;
    }

    imp->status &= ~IMPOBE;
    sim_debug(DEBUG_IMP, dptr, "UDP send - buffer full\n");
    return FALSE;
}

int32
imp_udp_poll_interval(UNIT *uptr)
{
    extern int32 tmxr_poll;

    return tmxr_poll;
}

t_stat
imp_udp_attach(UNIT *uptr, CONST char *cptr)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPUDP *imp_udp = (IMPUDP *)imp;
    t_stat status;

    if (cptr == NULL || *cptr == 0)
        return SCPE_ARG;

    status = udp_create (dptr, cptr, &imp_udp->link);
    if (status != SCPE_OK)
        return status;

    imp->status = 0;
    imp_udp_reset_send(uptr);
    imp_udp_reset_receive(uptr);

    return SCPE_OK;
}

t_stat
imp_udp_detach(UNIT *uptr)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPUDP *imp_udp = (IMPUDP *)imp;

    udp_release(dptr, imp_udp->link);
    return SCPE_OK;
}


/*
 * imp_udp_poll - update the IMP ready state from pending UDP datagrams
 *
 * Called when the host polls the input CSR.  Flag-only datagrams carry
 * the IMP's ready line state; a datagram with data is left buffered for
 * the normal receive path (no word is consumed here).
 */
void
imp_udp_poll(UNIT *uptr)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = (IMPDRV *)uptr->IMP_DRV;
    IMPUDP *imp_udp = (IMPUDP *)imp;

    if (imp_udp->ilen > 0 && imp_udp->ipos < imp_udp->ilen)
        return;                             /* data already buffered */
    while (1) {
        int32 count = udp_receive(dptr, imp_udp->link,
                                  imp_udp->rbuffer, _countof(imp_udp->rbuffer));
        uint16 flags;
        if (count <= 0)
            return;
        flags = imp_udp->rbuffer[0];
        if (flags & PFLG_READY)
            imp->status |= IMPIR;
        else
            imp->status &= ~IMPIR;
        if (flags & PFLG_FINAL) {
            if (count > 1) {
                imp_udp->ipos = 1;
                imp_udp->ilen = count;
                return;
            }
            /* a flag-only datagram: look for more */
        }
    }
}

IMPUDP imp_udp_data = {
    {
        imp_udp_attach, imp_udp_detach,
        imp_udp_reset_send, imp_udp_reset_receive,
        imp_udp_receive, imp_udp_send,
        imp_udp_poll_interval, imp_udp_poll
    }
};

/* reset device */
t_stat
imp_reset(DEVICE *dptr)
{
    UNIT *uptr = dptr->units;
    IMPDRV *imp = uptr->IMP_DRV;
    static t_bool first_time = TRUE;

    if (first_time) {
        first_time = FALSE;
        uptr->IMP_DRV = imp = &imp_null_data.driver;
    }

    uptr->STATUS = 0;
    imp_icsr = CSR_RDY;
    imp_ocsr = CSR_RDY;
    imp_reset_send(uptr);
    imp_reset_receive(uptr);
    return SCPE_OK;
}

/* attach device: */
t_stat
imp_attach(UNIT *uptr, CONST char *cptr)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = &imp_udp_data.driver;
    t_stat status;

    if (cptr == NULL || *cptr == 0)
        return SCPE_ARG;

    uptr->IMP_DRV = imp;
    status = imp->attach(uptr, cptr);
    if (status == SCPE_OK) {
        if ((uptr->filename = (char *)malloc(strlen(cptr)+1)) != NULL)
            strcpy(uptr->filename, cptr);
        uptr->flags |= UNIT_ATT;        /* attached */
    } else
        uptr->IMP_DRV = &imp_null_data.driver; /* failed - revert to imp_null */

    return status;
}

/* detach device: */
t_stat
imp_detach(UNIT *uptr)
{
    DEVICE *dptr = find_dev_from_unit(uptr);
    IMPDRV *imp = uptr->IMP_DRV;

    if (uptr->flags & UNIT_ATT) {
        if (uptr->filename != NULL) {
            free(uptr->filename);
            uptr->filename = NULL;
        }
        if (imp->detach)
            imp->detach(uptr);
        uptr->IMP_DRV = &imp_null_data.driver;
        uptr->flags &= ~UNIT_ATT;
    }
    return SCPE_OK;
}

static CONST char *help_text[] = {
    "Advanced Computer Commmunications LH-DH/11 IMP interface",
    ""
    "The IMP was an external processor that acted as a router on the ARPANET -",
    "the precursor to the Internet. The IMP provided a serial bidirectional",
    "interface to 1-4 hosts. The Local Host/Distant Host interface is the",
    "host side of that interface. In this implementation, the IMP is an",
    "external process that is accessed via UDP/IP. The LH-DH/11 IMP",
    "interface must be ATTACHed to <local_port>:<host>:<remote_port>",
    "where it is expected that the IMP emulator at <host>, listening",
    "to <remote_port> will talk to the LH-DH/11 interface at <local_port>.",
    NULL
};

t_stat
imp_help(FILE *st, DEVICE *dptr, UNIT *uptr, int32 flag, CONST char *cptr)
{
    CONST char **cpp;

    for (cpp = help_text; *cpp; cpp++)
        fprintf(st, "%s\n", *cpp);
    fprint_set_help(st, dptr);
    fprint_show_help(st, dptr);
    fprint_reg_help(st, dptr);
    return SCPE_OK;
}


CONST char *
imp_description(DEVICE *dptr)
{
    return "ACC LH-DH/11 IMP interface";
}
