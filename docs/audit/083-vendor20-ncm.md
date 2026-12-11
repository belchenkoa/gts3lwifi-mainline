# Vendor20 autonomous NCM update

Exact audited vendor standalone-48757857652-1, audit 48769083330-1, old vendor19 standalone-48153719831-1. Original pre-v19 backup stays untouched. Separate v19 hardlink backup. Temporary boot only. NCM static PC 172.16.42.2/24; tablet 172.16.42.1 TCP 8765. Single-purpose bounded receiver, no shell. Transport ACK is not installation success. SHA256 and ext4 checks precede atomic replacement. Failed transfers leave pending file and require investigation. No hardware validation yet. Never flash maintenance images persistently. Existing ADB installer unchanged.
