/*
 * Copyright (C) 2026 The gts3lwifi-mainline project
 * SPDX-License-Identifier: Apache-2.0
 *
 * The few LADSPA plugin API types gts3-speaker.c uses (the same file is the
 * postmarketOS LADSPA plugin), so it builds here without the LADSPA SDK.
 */
#ifndef GTS3_LADSPA_H
#define GTS3_LADSPA_H

typedef float LADSPA_Data;
typedef void *LADSPA_Handle;
typedef int LADSPA_Properties;
typedef int LADSPA_PortDescriptor;
typedef int LADSPA_PortRangeHintDescriptor;

#define LADSPA_PROPERTY_HARD_RT_CAPABLE 0x4
#define LADSPA_PORT_INPUT 0x1
#define LADSPA_PORT_OUTPUT 0x2
#define LADSPA_PORT_CONTROL 0x4
#define LADSPA_PORT_AUDIO 0x8
#define LADSPA_HINT_BOUNDED_BELOW 0x1
#define LADSPA_HINT_BOUNDED_ABOVE 0x2
#define LADSPA_HINT_DEFAULT_0 0x200

typedef struct {
	LADSPA_PortRangeHintDescriptor HintDescriptor;
	LADSPA_Data LowerBound;
	LADSPA_Data UpperBound;
} LADSPA_PortRangeHint;

typedef struct _LADSPA_Descriptor {
	unsigned long UniqueID;
	const char *Label;
	LADSPA_Properties Properties;
	const char *Name;
	const char *Maker;
	const char *Copyright;
	unsigned long PortCount;
	const LADSPA_PortDescriptor *PortDescriptors;
	const char *const *PortNames;
	const LADSPA_PortRangeHint *PortRangeHints;
	void *ImplementationData;
	LADSPA_Handle (*instantiate)(const struct _LADSPA_Descriptor *d, unsigned long rate);
	void (*connect_port)(LADSPA_Handle h, unsigned long port, LADSPA_Data *data);
	void (*activate)(LADSPA_Handle h);
	void (*run)(LADSPA_Handle h, unsigned long n);
	void (*run_adding)(LADSPA_Handle h, unsigned long n);
	void (*set_run_adding_gain)(LADSPA_Handle h, LADSPA_Data gain);
	void (*deactivate)(LADSPA_Handle h);
	void (*cleanup)(LADSPA_Handle h);
} LADSPA_Descriptor;

const LADSPA_Descriptor *ladspa_descriptor(unsigned long index);

#endif
