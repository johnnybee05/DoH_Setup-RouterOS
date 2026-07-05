<img width="1456" height="720" alt="gemini_generated_image_4f0sms4f0sms4f0s_optimized" src="https://github.com/user-attachments/assets/28ca510d-0761-4e7c-b60f-ce4dc97f7fd7" />
# DoH Setup Final - Advanced DNS over HTTPS Script

## Overview

`doh_setup_final.rsc` is an automated MikroTik RouterOS script that sets up secure DNS over HTTPS (DoH) with a production-grade watchdog and automatic certificate validation.

### Key Features

- **Automatic old configuration cleanup** - removes previous DoH settings
- **Automatic CA certificate download and import** - from two sources (curl.se with GitHub fallback)
- **Google DoH setup** - primary DNS server with certificate validation
- **Production watchdog script** - continuous DoH availability monitoring
- **Execution overlap protection** - prevents multiple watchdog instances from running simultaneously
- **NTP synchronization check** - warning when time is incorrect (critical for TLS)
- **Fallback mechanism** - switches between Google DoH and Cloudflare
- **Automatic recovery** - reactivates DoH when connectivity is restored

## Installation

### On MikroTik RouterOS

1. Connect via WinBox / SSH
2. Create a new script (`File > New > Script`)
3. Copy the contents of `doh_setup_final.rsc`
4. Run the script (Press the green play button)

### Alternatively via CLI

```bash
/rsc file import file-name=doh_setup_final.rsc
```

## Script Structure

### 1. Old Configuration Cleanup
Removes previous scheduler and watchdog scripts for a clean installation.

### 2. CA Certificate Download
The script downloads CA certificates from two sources:

| Source | URL |
|--------|-----|
| Primary | https://curl.se/ca/cacert.pem |
| Fallback | https://raw.githubusercontent.com/bagder/ca-bundle/master/ca-bundle.crt |

Certificates are automatically imported to the system and the temporary file is deleted.

### 3. DNS Configuration
- **Servers:** `8.8.8.8, 8.8.4.4` (Google DNS)
- **DoH Server:** `https://dns.google/dns-query`
- **Validation:** enabled (`verify-doh-cert=yes`)

### 4. Watchdog Script (`check-doh`)
Runs periodically and performs the following checks:

| Check | Description |
|-------|-------------|
| Zombie processes | Protection against parallel execution of multiple instances |
| NTP status | Warning when time is not synchronized |
| Google DoH availability | Primary connectivity test |
| Cloudflare fallback | Backup test if Google fails |
| DoH switching | Automatic DoH activation/deactivation |

### 5. Scheduler (`schedule-check-doh`)
- **Interval:** 5 minutes
- **Start:** at boot (`startup`)

### 6. Logging
All important events are logged to the system log with descriptive messages.

## Configuration

### Changing the DoH Server

Edit the line in the watchdog script:
```
/ip dns set use-doh-server="https://dns.google/dns-query" verify-doh-cert=yes
```

### Telegram Notifications

Uncomment and configure in the watchdog script:
```bash
/tool fetch url="https://api.telegram.org/bot<TOKEN>/sendMessage?chat_id=<ID>&text=MikroTik_DoH_Outage" output=none
```

## Monitoring

Check current status:
```bash
/ip dns print
/system scheduler print
/system script job print
```

View logs:
```bash
/log print where message~"DoH"
```

## Removal

To remove the entire configuration:
```bash
/system scheduler remove [find name="schedule-check-doh"]
/system script remove [find name="check-doh"]
/ip dns set servers="" use-doh-server="" verify-doh-cert=no
```

## Requirements

- **RouterOS v6.45+** (for DoH support)
- **Internet connection** for downloading CA certificates
- **NTP client** recommended for proper certificate validation

## Troubleshooting

| Issue | Description | Solution |
|-------|-------------|----------|
| Certificate download failed | Unable to fetch CA certificates | Check internet connection |
| Time not synchronized | NTP time sync issue | Configure NTP server |
| DoH servers unreachable | Network connectivity problem | Fallback to classic DNS automatic |
| Watchdog concurrent execution | Multiple watchdog instances detected | Automatically resolved |

## Version 

- **Current version:** 3.0 (Ultimate)
- **Last updated:** 2026-07-05
