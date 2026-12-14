/*
 * Copyright (C) 2026 The gts3lwifi-mainline project
 * SPDX-License-Identifier: Apache-2.0
 */
#include "gts3_speaker_fx.h"

#include <ladspa.h>
#include <math.h>
#include <stdlib.h>

#define CHUNK 256

enum { P_IN_L, P_IN_R, P_OUT_L, P_OUT_R, P_BOOST, P_LATENCY };

struct gts3_speaker_fx {
	const LADSPA_Descriptor *d;
	LADSPA_Handle h;
	unsigned int rate;
	LADSPA_Data in[2][CHUNK], out[2][CHUNK];
	LADSPA_Data boost, latency;
};

static int attach(struct gts3_speaker_fx *fx)
{
	fx->h = fx->d->instantiate(fx->d, fx->rate);
	if (!fx->h)
		return -1;
	fx->d->connect_port(fx->h, P_IN_L, fx->in[0]);
	fx->d->connect_port(fx->h, P_IN_R, fx->in[1]);
	fx->d->connect_port(fx->h, P_OUT_L, fx->out[0]);
	fx->d->connect_port(fx->h, P_OUT_R, fx->out[1]);
	fx->d->connect_port(fx->h, P_BOOST, &fx->boost);
	fx->d->connect_port(fx->h, P_LATENCY, &fx->latency);
	return 0;
}

struct gts3_speaker_fx *gts3_speaker_fx_open(unsigned int rate)
{
	struct gts3_speaker_fx *fx = calloc(1, sizeof(*fx));
	if (!fx)
		return NULL;
	fx->d = ladspa_descriptor(0);
	fx->rate = rate;
	if (!fx->d || attach(fx)) {
		free(fx);
		return NULL;
	}
	return fx;
}

int gts3_speaker_fx_reset(struct gts3_speaker_fx *fx)
{
	fx->d->cleanup(fx->h);
	return attach(fx);
}

void gts3_speaker_fx_close(struct gts3_speaker_fx *fx)
{
	if (!fx)
		return;
	if (fx->h)
		fx->d->cleanup(fx->h);
	free(fx);
}

static inline int16_t to_s16(float x)
{
	x *= 32768.0f;
	if (x > 32767.0f)
		return 32767;
	if (x < -32768.0f)
		return -32768;
	return (int16_t)lrintf(x);
}

void gts3_speaker_fx_process_s16(struct gts3_speaker_fx *fx, int16_t *buf, size_t frames)
{
	while (frames) {
		size_t n = frames < CHUNK ? frames : CHUNK;
		for (size_t i = 0; i < n; i++) {
			fx->in[0][i] = buf[2 * i] / 32768.0f;
			fx->in[1][i] = buf[2 * i + 1] / 32768.0f;
		}
		fx->d->run(fx->h, n);
		for (size_t i = 0; i < n; i++) {
			buf[2 * i] = to_s16(fx->out[0][i]);
			buf[2 * i + 1] = to_s16(fx->out[1][i]);
		}
		buf += 2 * n;
		frames -= n;
	}
}

void gts3_speaker_fx_process_f32(struct gts3_speaker_fx *fx, float *buf, size_t frames)
{
	while (frames) {
		size_t n = frames < CHUNK ? frames : CHUNK;
		for (size_t i = 0; i < n; i++) {
			fx->in[0][i] = buf[2 * i];
			fx->in[1][i] = buf[2 * i + 1];
		}
		fx->d->run(fx->h, n);
		for (size_t i = 0; i < n; i++) {
			buf[2 * i] = fx->out[0][i];
			buf[2 * i + 1] = fx->out[1][i];
		}
		buf += 2 * n;
		frames -= n;
	}
}
