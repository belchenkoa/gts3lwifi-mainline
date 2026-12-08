# Audit 076 — unique standalone sensor insertion

Run 48141567677 failed at Python line 17: original module-loading anchor occurs twice in pinned gsi-init (standalone and pmOS). Both required sensor modules passed presence checks before this assertion. Restrict insertion to the standalone block using preceding MD=/vendor/lib/modules/$(uname -r) line. Verified unique matching context against exact upstream source. Preserve fail-closed check and add meaningful assertion messages. No change to sensor runtime strategy or previous fixes. Hardware behavior still untested; no device writes.
