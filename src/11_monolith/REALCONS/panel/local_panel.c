/*
 * local_panel.c: in-process replacement for the Blinkenlight RPC client
 *
 * For the pidp11br (monolith) build, the PiDP-11 panel server runs as
 * threads inside the simulator.  This file implements the client-side
 * blinkenlight_api_client_* functions against the in-process panel
 * instead of a remote ONC-RPC server, keeping the REALCONS console logic
 * (realcons.c, realcons_console_pdp11_70.c) unchanged.
 *
 * Portions derived from BlinkenBone (blinkenlight_api_client.c and the
 * server RPC procedures), Copyright (c) 2012-2016 Joerg Hoppe,
 * MIT license (see LICENSE.BlinkenBone).
 */

/* _GNU_SOURCE is supplied by the SIMH makefile */
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>

#include "blinkenlight_api_client.h"
#include "blinkenlight_panels.h"
#include "bitcalc.h"

#ifndef PIDP11_NO_PANEL
/* in-process panel engine (REALCONS/panel/server/server_common.c) */
#include "globals.h"
#include "gpiopattern.h"
#include "rpc_blinkenlight_api.h"

extern int pidp11_panel_engine_init(void);
extern int pidp11_panel_engine_start(void);
extern void pidp11_panel_engine_stop(void);
#endif

static void
local_error(blinkenlight_api_client_t *_this, const char *text)
{
    snprintf(_this->error_text, sizeof(_this->error_text), "%s", text);
    _this->error_file = __FILE__;
    _this->error_line = __LINE__;
}

/*
 * Constructor / destructor / error text: same contract as the RPC client.
 */
blinkenlight_api_client_t *blinkenlight_api_client_constructor(void)
{
    blinkenlight_api_client_t *_this;

    _this = (blinkenlight_api_client_t *) malloc(sizeof(blinkenlight_api_client_t));
    if (_this == NULL)
        return NULL;
    _this->connected = 0;
    _this->rpc_server_hostname = NULL;
    _this->rpc_client = NULL;
    _this->panel_list = blinkenlight_panels_constructor();
    _this->error_text[0] = '\0';
    _this->error_file = NULL;
    _this->error_line = 0;
    return _this;
}

void blinkenlight_api_client_destructor(blinkenlight_api_client_t *_this)
{
    if (_this == NULL)
        return;
    if (_this->connected)
        blinkenlight_api_client_disconnect(_this);
    blinkenlight_panels_destructor(_this->panel_list);
    free(_this->rpc_server_hostname);
    free(_this);
}

char *blinkenlight_api_client_get_error_text(blinkenlight_api_client_t *_this)
{
    static char buffer[2048];

    snprintf(buffer, sizeof(buffer), "%s (in %s, line %d)",
        _this->error_text,
        _this->error_file ? _this->error_file : "(unknown)",
        _this->error_line);
    return buffer;
}

#ifndef PIDP11_NO_PANEL

/*
 * Find the in-process server panel matching a client-side panel (same index).
 */
static blinkenlight_panel_t *
local_server_panel(blinkenlight_api_client_t *_this, blinkenlight_panel_t *client_p)
{
    if (blinkenlight_panel_list == NULL || client_p == NULL ||
            client_p->index >= blinkenlight_panel_list->panels_count) {
        local_error(_this, "in-process panel not available");
        return NULL;
    }
    return &blinkenlight_panel_list->panels[client_p->index];
}

blinkenlight_api_status_t
blinkenlight_api_client_connect(blinkenlight_api_client_t *_this, char *hostname)
{
    if (_this->connected) {
        local_error(_this, "Already connected");
        return 1;
    }
    if (pidp11_panel_engine_init() != 0) {
        local_error(_this, "Cannot initialize in-process panel engine");
        return 1;
    }
    if (pidp11_panel_engine_start() != 0) {
        local_error(_this, "Cannot start in-process panel engine");
        return 1;
    }
    _this->rpc_server_hostname = strdup(hostname ? hostname : "localhost");
    _this->connected = 1;
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_disconnect(blinkenlight_api_client_t *_this)
{
    if (!_this->connected) {
        local_error(_this, "Not connected");
        return 1;
    }
    pidp11_panel_engine_stop();
    _this->connected = 0;
    free(_this->rpc_server_hostname);
    _this->rpc_server_hostname = NULL;
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_serverinfo(blinkenlight_api_client_t *_this,
    char *buffer, int buffersize)
{
    snprintf(buffer, buffersize, "pidp11br - in-process PiDP-11 panel\n");
    return 0;
}

/*
 * Copy the controls of one server panel into the client's panel list.
 */
static void
local_copy_controls(blinkenlight_panel_list_t *dst_list, blinkenlight_panel_t *dst_p,
    blinkenlight_panel_t *src_p)
{
    unsigned i;
    blinkenlight_control_t *dc;

    for (i = 0; i < src_p->controls_count; i++) {
        blinkenlight_control_t *sc = &src_p->controls[i];
        dc = blinkenlight_add_control(dst_list, dst_p);
        dc->type = sc->type;
        dc->is_input = sc->is_input;
        strcpy(dc->name, sc->name);
        dc->radix = sc->radix;
        dc->value_bitlen = sc->value_bitlen;
        dc->value_bytelen = sc->value_bytelen;
    }
}

blinkenlight_api_status_t
blinkenlight_api_client_get_controls(blinkenlight_api_client_t *_this,
    blinkenlight_panel_t *p)
{
    blinkenlight_panel_t *sp = local_server_panel(_this, p);

    if (sp == NULL)
        return 1;
    if (p->controls_count != 0) {
        local_error(_this, "client panel controls already loaded");
        return 1;
    }
    local_copy_controls(_this->panel_list, p, sp);
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_panels_and_controls(blinkenlight_api_client_t *_this)
{
    unsigned i_panel;

    if (blinkenlight_panel_list == NULL) {
        local_error(_this, "in-process panel not initialized");
        return 1;
    }
    blinkenlight_panels_clear(_this->panel_list);
    for (i_panel = 0; i_panel < blinkenlight_panel_list->panels_count; i_panel++) {
        blinkenlight_panel_t *sp = &blinkenlight_panel_list->panels[i_panel];
        blinkenlight_panel_t *p = blinkenlight_add_panel(_this->panel_list);
        strcpy(p->name, sp->name);
        p->default_radix = sp->default_radix;
        p->controls_outputs_count = sp->controls_outputs_count;
        p->controls_inputs_count = sp->controls_inputs_count;
        p->controls_inputs_values_bytecount = sp->controls_inputs_values_bytecount;
        p->controls_outputs_values_bytecount = sp->controls_outputs_values_bytecount;
        local_copy_controls(_this->panel_list, p, sp);
    }
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_inputcontrols_values(blinkenlight_api_client_t *_this,
    blinkenlight_panel_t *p)
{
    blinkenlight_panel_t *sp = local_server_panel(_this, p);
    uint64_t now_us;
    unsigned i;

    if (sp == NULL)
        return 1;
    if (sp->controls_count != p->controls_count) {
        local_error(_this, "control count mismatch between client and panel");
        return 1;
    }

    /* let the panel engine refresh the input control values from GPIO */
    if (blinkenlight_callback_handlers.panel_get_controlvalues != NULL)
        blinkenlight_callback_handlers.panel_get_controlvalues(sp);

    now_us = historybuffer_now_us();
    for (i = 0; i < sp->controls_count; i++) {
        blinkenlight_control_t *sc = &sp->controls[i];
        blinkenlight_control_t *cc = &p->controls[i];
        uint64_t val;

        if (!sc->is_input)
            continue;
        if (sc->fmax) {
            unsigned i_bit;
            historybuffer_get_average_vals(sc->history, 1000000 / sc->fmax, now_us,
                /* bitmode */ 1);
            val = 0;
            for (i_bit = 0; i_bit < sc->value_bitlen; i_bit++)
                if (sc->averaged_value_bits[i_bit] > 128)
                    val |= (uint64_t) 1 << i_bit;
        } else
            val = sc->value;

        cc->value_previous = cc->value;
        cc->value = val;
    }
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_set_outputcontrols_values(blinkenlight_api_client_t *_this,
    blinkenlight_panel_t *p)
{
    blinkenlight_panel_t *sp = local_server_panel(_this, p);
    uint64_t now_us;
    unsigned i;

    if (sp == NULL)
        return 1;
    if (sp->controls_count != p->controls_count) {
        local_error(_this, "control count mismatch between client and panel");
        return 1;
    }

    now_us = historybuffer_now_us();
    for (i = 0; i < sp->controls_count; i++) {
        blinkenlight_control_t *sc = &sp->controls[i];
        blinkenlight_control_t *cc = &p->controls[i];
        uint64_t value;

        if (!sc->is_input) {
            value = cc->value;
            /* the RPC path transmitted value_bytelen bytes, then masked to value_bitlen */
            if (sc->value_bytelen < 8)
                value &= ((uint64_t) 1 << (8 * sc->value_bytelen)) - 1;
            sc->value = value & BitmaskFromLen64[sc->value_bitlen];
            if (blinkenlight_callback_handlers.panel_set_controlvalue != NULL)
                blinkenlight_callback_handlers.panel_set_controlvalue(sp, sc);
            if (sc->fmax > 0)
                historybuffer_set_val(sc->history, now_us, sc->value);
        }
    }
    if (blinkenlight_callback_handlers.panel_set_controlvalues != NULL)
        blinkenlight_callback_handlers.panel_set_controlvalues(sp, /* force_all */ 0);

    for (i = 0; i < p->controls_count; i++) {
        blinkenlight_control_t *cc = &p->controls[i];
        if (!cc->is_input)
            cc->value_previous = cc->value;
    }
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_object_param(blinkenlight_api_client_t *_this,
    unsigned *param_value, unsigned object_class, unsigned object_handle,
    unsigned param_handle)
{
    blinkenlight_panel_t *p;

    *param_value = 0;
    if (object_class != RPC_PARAM_CLASS_PANEL)
        return RPC_ERR_PARAM_ILL_CLASS;
    if (blinkenlight_panel_list == NULL ||
            object_handle >= blinkenlight_panel_list->panels_count)
        return RPC_ERR_PARAM_ILL_OBJECT;
    p = &blinkenlight_panel_list->panels[object_handle];
    switch (param_handle) {
    case RPC_PARAM_HANDLE_PANEL_BLINKENBOARDS_STATE:
        if (blinkenlight_callback_handlers.panel_get_state != NULL)
            *param_value = blinkenlight_callback_handlers.panel_get_state(p);
        return RPC_ERR_OK;
    case RPC_PARAM_HANDLE_PANEL_MODE:
        if (blinkenlight_callback_handlers.panel_get_mode != NULL)
            *param_value = blinkenlight_callback_handlers.panel_get_mode(p);
        else
            *param_value = p->mode;
        return RPC_ERR_OK;
    default:
        return RPC_ERR_PARAM_ILL_PARAM;
    }
}

blinkenlight_api_status_t
blinkenlight_api_client_set_object_param(blinkenlight_api_client_t *_this,
    unsigned object_class, unsigned object_handle, unsigned param_handle,
    unsigned param_value)
{
    blinkenlight_panel_t *p;

    if (object_class != RPC_PARAM_CLASS_PANEL)
        return RPC_ERR_PARAM_ILL_CLASS;
    if (blinkenlight_panel_list == NULL ||
            object_handle >= blinkenlight_panel_list->panels_count)
        return RPC_ERR_PARAM_ILL_OBJECT;
    p = &blinkenlight_panel_list->panels[object_handle];
    switch (param_handle) {
    case RPC_PARAM_HANDLE_PANEL_BLINKENBOARDS_STATE:
        if (blinkenlight_callback_handlers.panel_set_state != NULL)
            blinkenlight_callback_handlers.panel_set_state(p, param_value);
        return RPC_ERR_OK;
    case RPC_PARAM_HANDLE_PANEL_MODE:
        p->mode = param_value;
        if (blinkenlight_callback_handlers.panel_set_mode != NULL)
            blinkenlight_callback_handlers.panel_set_mode(p, param_value);
        if (blinkenlight_callback_handlers.panel_set_controlvalues != NULL)
            blinkenlight_callback_handlers.panel_set_controlvalues(p, /* force_all */ 1);
        return RPC_ERR_OK;
    default:
        return RPC_ERR_PARAM_ILL_PARAM;
    }
}

#else /* PIDP11_NO_PANEL: headless build (e.g. x86), no GPIO panel engine */

blinkenlight_api_status_t
blinkenlight_api_client_connect(blinkenlight_api_client_t *_this, char *hostname)
{
    local_error(_this, "no panel support compiled in (headless build)");
    return 1;
}

blinkenlight_api_status_t
blinkenlight_api_client_disconnect(blinkenlight_api_client_t *_this)
{
    if (!_this->connected) {
        local_error(_this, "Not connected");
        return 1;
    }
    _this->connected = 0;
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_serverinfo(blinkenlight_api_client_t *_this,
    char *buffer, int buffersize)
{
    snprintf(buffer, buffersize, "pidp11br - headless build (no panel)\n");
    return 0;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_controls(blinkenlight_api_client_t *_this,
    blinkenlight_panel_t *p)
{
    local_error(_this, "no panel support compiled in (headless build)");
    return 1;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_panels_and_controls(blinkenlight_api_client_t *_this)
{
    local_error(_this, "no panel support compiled in (headless build)");
    return 1;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_inputcontrols_values(blinkenlight_api_client_t *_this,
    blinkenlight_panel_t *p)
{
    local_error(_this, "no panel support compiled in (headless build)");
    return 1;
}

blinkenlight_api_status_t
blinkenlight_api_client_set_outputcontrols_values(blinkenlight_api_client_t *_this,
    blinkenlight_panel_t *p)
{
    local_error(_this, "no panel support compiled in (headless build)");
    return 1;
}

blinkenlight_api_status_t
blinkenlight_api_client_get_object_param(blinkenlight_api_client_t *_this,
    unsigned *param_value, unsigned object_class, unsigned object_handle,
    unsigned param_handle)
{
    *param_value = 0;
    return RPC_ERR_PARAM_ILL_CLASS;
}

blinkenlight_api_status_t
blinkenlight_api_client_set_object_param(blinkenlight_api_client_t *_this,
    unsigned object_class, unsigned object_handle, unsigned param_handle,
    unsigned param_value)
{
    return RPC_ERR_PARAM_ILL_CLASS;
}

#endif /* PIDP11_NO_PANEL */
