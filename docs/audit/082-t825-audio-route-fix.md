# T825 iteration 20: audio route isolation

Hardware tinymix: 1343 controls, Bottom 1/2 DAC Volume 195; primary and quaternary MultiMedia1 switches Off; Top DAC controls absent. Four RT5508 probe successfully. T825 DTS explicitly reserves TLMM 58–61 and removes spk-top-dai-link due to TrustZone ownership risk. Do not enable it. Independent gain gating restores intended primary route while keeping conservative gain. T820 retains independent top route. No physical audio validation yet. Autonomous USB and vibrator remain separate pending work; do not claim implemented.
