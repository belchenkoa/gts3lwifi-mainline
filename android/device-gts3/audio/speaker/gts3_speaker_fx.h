/*
 * Copyright (C) 2026 The gts3lwifi-mainline project
 * SPDX-License-Identifier: Apache-2.0
 *
 * The Tab S3's speaker sound for the audio HAL: the stock firmware's speaker
 * processing (Samsung's SoundBooster), re-created from measurements
 * (gts3-speaker.c, the same file as postmarketOS's LADSPA plugin). Stereo,
 * processed in place, with a fixed delay of GTS3_SPEAKER_FX_LATENCY frames.
 */
#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define GTS3_SPEAKER_FX_LATENCY 1024

struct gts3_speaker_fx;

struct gts3_speaker_fx *gts3_speaker_fx_open(unsigned int rate);
/* Forget the audio so far (a new stream, or after standby) */
int gts3_speaker_fx_reset(struct gts3_speaker_fx *fx);
void gts3_speaker_fx_close(struct gts3_speaker_fx *fx);
/* Interleaved stereo, in place */
void gts3_speaker_fx_process_s16(struct gts3_speaker_fx *fx, int16_t *buf, size_t frames);
void gts3_speaker_fx_process_f32(struct gts3_speaker_fx *fx, float *buf, size_t frames);

#ifdef __cplusplus
}
#endif
