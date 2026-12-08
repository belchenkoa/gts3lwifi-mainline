# Audit 074 — actual QDSP6 module filenames

Run 48139562645 failed in audio helper's preflight, not compilation: all seven required providers exist in the pinned kernel artifact under q6core, q6afe, q6afe_dai, q6adm, q6routing, q6asm and q6asm_dai. The initial expected snd_soc_ prefix was incorrect. Use observed names and retain the fail-closed presence check. No kernel, system or vendor rebuild; retain all hardware-confirmed fixes. Runtime ALSA registration remains unverified. No automatic device writes.
