# DoH setup + watchdog for MikroTik RouterOS 7

The script configures DNS over HTTPS with certificate verification on the router and installs a watchdog mechanism that monitors the availability of the DoH server and, in case of a problem, switches to a backup or falls back to plain DNS.

File: `doh_setup_v2.rsc`

---

## What the script does

1. Removes the old installation (`check-doh`, `schedule-check-doh`), so it can be run repeatedly.
2. Detects whether RouterOS supports a built-in trust store. If it does, no certificates are downloaded or imported. If not, it downloads a CA bundle as a fallback.
3. Adds static DNS records for `dns.google` (8.8.8.8, 8.8.4.4) — a bootstrap so that the DoH hostname can be resolved locally.
4. Sets `servers`, `allow-remote-requests=yes` and `verify-doh-cert=yes`. **It deliberately does not set `use-doh-server`.**
5. Creates the `check-doh` script and a scheduler that runs it every 5 minutes and at router startup.
6. Runs the script once — only that run enables DoH, and only if the test passes.

Points 4 and 6 are the main safety net: if anything fails, the router still resolves through plain DNS servers. DoH is enabled only when it is demonstrably working, including certificate validation.

---

## Requirements

| Item | Note |
|---|---|
| RouterOS | 7.x (DoH has existed since 6.47, the script is written for 7) |
| RouterOS 7.16+ | recommended — it has a built-in trust store, so the CA import is not needed |
| Synchronized time | The NTP client must be running, otherwise certificate validation fails |
| User permissions | `read`, `write`, `test`, `policy` (to install the script and the scheduler) |

---

## Installation

Upload the file to the router (Winbox → Files, or scp/sftp) and run:

```
/import file-name=doh_setup_v2.rsc
```

Follow the progress in the log:

```
/log print where message~"DoH-Setup"
```

Verify the result:

```
/ip dns print
/system scheduler print
```

After a successful installation, `use-doh-server` holds the value `https://dns.google/dns-query`. If it is empty, the watchdog test did not pass — see the Troubleshooting section.

---

## Configuration

### Changing the DoH provider

The values live in **two places**:

**a) Section `0) INSTALLER CONFIGURATION`** in the `.rsc` file — hostname and IP addresses for the static DNS records:

```
:local iDohHost   "dns.google"
:local iDohIp1    [:toip "8.8.8.8"]
:local iDohIp2    [:toip "8.8.4.4"]
```

**b) Section `CONFIGURATION`** inside the `check-doh` script (`/system script edit check-doh source`):

```
:local dnsQuery   "AAABAAABAAAAAAAAA3d3dwdleGFtcGxlA2NvbQAAAQAB"
:local dohPrimary "https://dns.google/dns-query"
:local dohBackup  "https://1.1.1.1/dns-query"
```

The test URLs are assembled automatically as `<endpoint>?dns=<dnsQuery>`. `dnsQuery` is a DNS query per RFC 8484 encoded in base64url — an A record for `www.example.com`, class IN, 33 bytes. Every DoH server accepts this format, so you do not need to change it when switching providers.

The simplest way to make a change: edit the `.rsc` file and run `/import` again — the old installation removes itself.

### Provider compatibility

According to MikroTik's documentation, Cloudflare, Google, NextDNS and OpenDNS work. Mullvad, Yandex, UncensoredDNS and Quad9 are listed as incompatible.

The backup server is deliberately `https://1.1.1.1/dns-query` — it is specified by IP, so it needs no DNS resolution and works even when resolving is completely broken. If you replace it with a hostname variant, **add a static DNS record for it**.

### Other watchdog parameters

| Variable | Default | Meaning |
|---|---|---|
| `failLimit` | `3` | How many consecutive failures disable DoH (3 × 5 min = 15 min) |
| `pingTarget` | `8.8.8.8` | Target for verifying that the internet works at all |

You change the check interval on the scheduler:

```
/system scheduler set schedule-check-doh interval=2m
```

---

## How the watchdog decides

On every run it goes through the following sequence and stops without touching the configuration at the first condition that is met:

1. **Is another instance already running?** → stop (concurrency protection)
2. **Uptime < 3 min?** → stop (WAN, DHCP and NTP may not be ready yet)
3. **NTP not synchronized?** → stop (without the correct time the certificate cannot be validated)

Only then does it test the DoH endpoints themselves and decide:

| State | Action |
|---|---|
| Primary DoH responds | sets the primary, flushes the cache, resets the counter |
| Primary no, backup yes | switches to the backup, flushes the cache, resets the counter |
| Neither | verifies with a ping whether the internet is up |
| ↳ internet is up | increments the counter; after `failLimit` failures it disables DoH and flushes the cache |
| ↳ internet is down | leaves the configuration alone (it is not a DoH problem) |

The ping is only performed in the last branch. During normal operation it therefore never runs at all, and the watchdog generates just one HTTPS request every 5 minutes.

The test targets the `/dns-query` endpoint directly, sends a wire-format query with the `Accept:application/dns-message` header and validates the certificate via `check-certificate=yes-without-crl` — that is, over the same chain that `verify-doh-cert=yes` requires. When the test passes, it is certain that enabling DoH will not break DNS.

The counter is the global variable `dohFailCount`; after a reboot it starts from zero. You can read its current value via `/system script environment print`.

---

## Firewall — read this

The script sets `allow-remote-requests=yes`, which opens port 53 on **all** interfaces. Without a firewall you turn the router into an open resolver that can be abused for DNS amplification attacks.

The file contains ready-made rules; just uncomment them and adjust the interface list name:

```
/ip firewall filter add chain=input in-interface-list=WAN protocol=udp dst-port=53 action=drop comment="drop DNS from WAN"
/ip firewall filter add chain=input in-interface-list=WAN protocol=tcp dst-port=53 action=drop comment="drop DNS from WAN"
```

If you already have a general `drop all not from LAN` at the end of the input chain, you are fine. Verify:

```
/ip firewall filter print chain=input
```

---

## Logging

All messages carry the prefix `DoH-Setup` (installation) or `DoH-Watchdog` (runtime).

```
/log print where message~"DoH-"
/log print follow where message~"DoH-Watchdog"
```

| Level | When |
|---|---|
| `info` | ordinary state transitions, activation of the primary DoH |
| `warning` | switching to the backup, unsynchronized time, internet outage, failure counting |
| `error` | DoH disabled after the limit is exhausted, CA import failure |

---

## Troubleshooting

**`use-doh-server` is empty after installation**

The watchdog test did not pass. Run it manually and watch the log:

```
/system script run check-doh
/log print where message~"DoH-Watchdog"
```

The most common causes: unsynchronized time, a missing trusted CA, or a blocked outgoing port 443.

**A manual fetch returns `Fetch failed with status 400`**

The endpoint received the request but rejected it as invalid. Typically the JSON parameter `?name=` is being sent to `/dns-query`, which expects the wire format `?dns=`. Google has its JSON API at `/resolve`, Cloudflare at `/dns-query` with the `Accept:application/dns-json` header. The script uses the wire format precisely because it works the same way with both.

Narrowing down where the problem is:

```
# the full test including the endpoint
/tool fetch url="https://dns.google/dns-query?dns=AAABAAABAAAAAAAAA3d3dwdleGFtcGxlA2NvbQAAAQAB" check-certificate=yes-without-crl output=none

# TLS and the certificate only
/tool fetch url="https://dns.google" check-certificate=yes-without-crl output=none
```

If the second one passes and the first does not, the certificates are fine and the problem is in the URL or on the provider's side.

**"certificate verification failed" in the log, or the test keeps failing**

Check the time and the trust store:

```
/system ntp client print
/certificate settings print
```

`builtin-trust-store` must contain `dns` (the `default` value includes it). On older ROS, check that the import went through:

```
/certificate print where name~"^cacert"
```

**DoH keeps cycling on and off**

Increase `failLimit` or lengthen the scheduler interval. If the problem persists, the provider is unstable — try a different one.

**I want to disable DoH temporarily**

```
/system scheduler disable schedule-check-doh
/ip dns set use-doh-server=""
/ip dns cache flush
```

**Complete uninstallation**

```
/system scheduler remove [find where name="schedule-check-doh"]
/system script remove [find where name="check-doh"]
/ip dns set use-doh-server="" verify-doh-cert=no
/ip dns static remove [find where comment="DoH bootstrap"]
/ip dns cache flush
```

---

## Implementation notes

- The file is entirely in ASCII without diacritics. This avoids encoding problems both during `/import` and in the log.
- `[...]` is **not expanded** inside quotes in RouterOS. All log lines therefore use concatenation: `:log info ("text " . [:tostr [...]])`.
- The installation is idempotent — a repeated `/import` first cleans up the previous installation and does not create duplicate static records or certificates.
- Downloading the CA bundle manually via `check-certificate=no` is a bootstrap problem: the trust anchor is downloaded over a channel that nobody verifies. On ROS 7.16+ this branch never runs at all. If you are on an older version and this matters to you, download the bundle on a PC, verify its SHA-256 and upload it to the router manually — then all you need is `/certificate import`.
- Disabling DoH is a last resort, not a first reaction. The three-tier logic (primary → backup → plain DNS) minimizes the time during which queries are unencrypted.

---

## Links

- [DNS — RouterOS Manual](https://manual.mikrotik.com/docs/network-management/dns)
- [Certificates — RouterOS Manual](https://manual.mikrotik.com/docs/authentication-authorization-accounting/certificates)
- [Fetch — RouterOS Documentation](https://help.mikrotik.com/docs/spaces/ROS/pages/8978514/Fetch)
