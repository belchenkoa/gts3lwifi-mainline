# Iteration 22: independent hardware-test APK and Bluetooth experiment

Original MultimediaDiagnostics-V21 confirms persist.bluetooth.system_audio_hal.enabled=true, separate sysbta and default providers, software offload disabled. TrebleDroid switches the stack through this property. Do not change HCI, offload or vendor service identity. Host script defaults to read-only inventory; explicit -Apply switches to vendor provider, -RestoreSystem restores true. This is a reversible experiment, not yet tested on hardware; vendor21 can be used without reflashing. No automated reboot.

Hardware test APK uses public Android APIs, generated low-level stereo tone/melody, actual AudioTrack routed device, microphone record/playback, vibrator capability and request, pen/touch input, camera enumeration, sensor and codec inventory, user result marking and text export. No Internet permission, no bundled copyrighted audio, no privileged permission. Camera capture, sensor live graphs, automated performance and video test clips still missing. Enumeration is not functional verification. Testkey is for development only.

APK is built separately using cached AOSP checkout, same runner lock/concurrency as vendor. No change to Android vendor packaging, no installation action. Install via adb after verified successful CI. Keep source outside device-gts3 so APK changes do not trigger vendor rebuild. 
