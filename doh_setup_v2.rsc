# #############################################################################
#  DoH (DNS over HTTPS) setup + watchdog  --  RouterOS 7.x
#  Version 2.1
#    - test query rewritten to RFC 8484 wire format (?dns=...)
#      The /dns-query endpoint does not accept the JSON parameter ?name= -> HTTP 400.
#    - ping is performed only after both DoH endpoints have failed
#
#  NOTE: the file is deliberately all ASCII (no diacritics) so that no
#  encoding problems can occur during /import or in the log.
# #############################################################################

:log info "DoH-Setup: installation start."

# =============================================================================
# 0) INSTALLER CONFIGURATION
#    When changing the provider, also update the CONFIGURATION section
#    inside the check-doh script.
# =============================================================================
:local iDohHost   "dns.google"
:local iDohIp1    [:toip "8.8.8.8"]
:local iDohIp2    [:toip "8.8.4.4"]
:local iPlainDns  "8.8.8.8,8.8.4.4"

# =============================================================================
# 1) Clean up the old configuration
# =============================================================================
:log info "DoH-Setup: removing the old configuration."
:do { /system scheduler remove [find where name="schedule-check-doh"] } on-error={}
:do { /system script    remove [find where name="check-doh"] }          on-error={}

# =============================================================================
# 2) Trusted CAs
#    ROS 7.16+ has a built-in trust store (builtin-trust-store) which by
#    default also covers the "dns" service -> no CA import is needed.
#    Manual bundle download is used only as a fallback on older versions.
# =============================================================================
:local iBuiltinOk    false
:local iTrustStore   ""

:do {
    :set iTrustStore [:tostr [/certificate settings get builtin-trust-store]]
    :set iBuiltinOk true
} on-error={
    :log info "DoH-Setup: built-in trust store not available (older ROS)."
}

:if ($iBuiltinOk) do={
    :log info ("DoH-Setup: built-in trust store = " . $iTrustStore)
    :if (!(($iTrustStore ~ "dns") or ($iTrustStore ~ "all") or ($iTrustStore ~ "default"))) do={
        :log warning "DoH-Setup: builtin-trust-store does not contain 'dns' -- DoH certificate verification will fail!"
    }
} else={
    # ---- Fallback: manual CA bundle import (only for older RouterOS) ----
    # SECURITY NOTE: downloading a trust anchor via check-certificate=no
    # is the classic bootstrap problem -- at that moment nobody verifies
    # the connection. Safer option: download the bundle on a PC, verify its
    # SHA-256 and upload it to the router via Winbox/SFTP, then just run
    # /certificate import.
    :log info "DoH-Setup: downloading CA bundle (curl.se)."
    :local iCaFetched false
    :do {
        /tool fetch url="https://curl.se/ca/cacert.pem" check-certificate=no dst-path="cacert.pem"
        :set iCaFetched true
    } on-error={
        :log error "DoH-Setup: CA bundle download failed."
    }

    :if ($iCaFetched) do={
        # idempotence: delete certificates from previous runs, otherwise
        # duplicates cacert.pem_0, _1, ... pile up and needlessly fill NVRAM
        :do { /certificate remove [find where name~"^cacert"] } on-error={}
        :do {
            /certificate import file-name=cacert.pem passphrase="" trust-store=all
            :log info "DoH-Setup: CA certificates imported."
        } on-error={
            :log error "DoH-Setup: CA import failed."
        }
        :do { /file remove [find where name="cacert.pem"] } on-error={}
    }
}

# =============================================================================
# 3) Static DNS records for the DoH hostname (bootstrap)
#    Without them, bringing DoH up depends on /ip dns servers surviving a
#    reboot and DHCP client interference. With a static record the resolving
#    is local.
# =============================================================================
:if ([:len [/ip dns static find where name=$iDohHost and address=$iDohIp1]] = 0) do={
    /ip dns static add name=$iDohHost address=$iDohIp1 ttl=1d comment="DoH bootstrap"
}
:if ([:len [/ip dns static find where name=$iDohHost and address=$iDohIp2]] = 0) do={
    /ip dns static add name=$iDohHost address=$iDohIp2 ttl=1d comment="DoH bootstrap"
}

# =============================================================================
# 4) Basic DNS configuration
#    use-doh-server is deliberately NOT SET here -- the watchdog turns it on
#    only after it has verified that the DoH endpoint really works, including
#    certificate validation.
#    Fail-safe: if something goes wrong, the router still resolves via plain DNS.
# =============================================================================
/ip dns set servers=$iPlainDns allow-remote-requests=yes verify-doh-cert=yes
:log warning "DoH-Setup: allow-remote-requests=yes -- verify that port 53 is blocked from WAN!"

# Prepared rules (uncomment and adjust the WAN interface list name):
# /ip firewall filter add chain=input in-interface-list=WAN protocol=udp dst-port=53 action=drop comment="drop DNS from WAN"
# /ip firewall filter add chain=input in-interface-list=WAN protocol=tcp dst-port=53 action=drop comment="drop DNS from WAN"

# =============================================================================
# 5) Watchdog script
# =============================================================================
:log info "DoH-Setup: creating the check-doh script."

/system script add \
    name=check-doh \
    dont-require-permissions=yes \
    policy=read,write,test \
    comment="DoH watchdog" \
    source={
        # ------------------------- CONFIGURATION -----------------------------
        # The test string is a DNS query per RFC 8484 encoded in base64url:
        # an A record for www.example.com, class IN, 33 bytes.
        # Google and Cloudflare accept the same format -- no need to change it.
        :local dnsQuery      "AAABAAABAAAAAAAAA3d3dwdleGFtcGxlA2NvbQAAAQAB"
        :local dohPrimary     "https://dns.google/dns-query"
        :local dohBackup      "https://1.1.1.1/dns-query"
        :local pingTarget     [:toip "8.8.8.8"]
        :local failLimit      3
        # ---------------------------------------------------------------------

        :local dohPrimaryTest ($dohPrimary . "?dns=" . $dnsQuery)
        :local dohBackupTest  ($dohBackup  . "?dns=" . $dnsQuery)

        :global dohFailCount
        :if ([:typeof $dohFailCount] = "nothing") do={ :set dohFailCount 0 }

        :local proceed true

        # A) Concurrency protection -- terminates ITSELF, not the "duplicate"
        :local jobs 0
        :do { :set jobs [:len [/system script job find where script="check-doh"]] } on-error={ :set jobs 0 }
        :if ($jobs > 1) do={
            :log warning "DoH-Watchdog: another instance is already running, ending this run."
            :set proceed false
        }

        # B) Give the router time after startup (WAN, DHCP, NTP may not be ready yet)
        :if ($proceed) do={
            :if ([/system resource get uptime] < 3m) do={
                :log info "DoH-Watchdog: the router has just booted, test skipped."
                :set proceed false
            }
        }

        # C) Time -- without the correct time, certificate validation fails.
        #    In that case we deliberately make NO decision.
        :if ($proceed) do={
            :local timeOk true
            :do {
                :if ([/system ntp client get status] != "synchronized") do={ :set timeOk false }
            } on-error={}
            :if (!$timeOk) do={
                :log warning "DoH-Watchdog: time not synchronized, configuration unchanged."
                :set proceed false
            }
        }

        :if ($proceed) do={
            # D) Test of the actual DoH endpoint (not just the provider's web root).
            #    check-certificate=yes-without-crl verifies the same chain that
            #    will be needed for verify-doh-cert=yes.
            :local dohOk    false
            :local backupOk false

            :do {
                /tool fetch url=$dohPrimaryTest http-header-field="Accept:application/dns-message" \
                    check-certificate=yes-without-crl output=none
                :set dohOk true
            } on-error={ :set dohOk false }

            :if (!$dohOk) do={
                :do {
                    /tool fetch url=$dohBackupTest http-header-field="Accept:application/dns-message" \
                        check-certificate=yes-without-crl output=none
                    :set backupOk true
                } on-error={ :set backupOk false }
            }

            # E) Decision logic
            :local cur [/ip dns get use-doh-server]

            :if ($dohOk) do={
                :set dohFailCount 0
                :if ($cur != $dohPrimary) do={
                    /ip dns set use-doh-server=$dohPrimary verify-doh-cert=yes
                    /ip dns cache flush
                    :log info ("DoH-Watchdog: primary DoH activated -- " . $dohPrimary)
                }
            } else={
                :if ($backupOk) do={
                    :set dohFailCount 0
                    :if ($cur != $dohBackup) do={
                        /ip dns set use-doh-server=$dohBackup verify-doh-cert=yes
                        /ip dns cache flush
                        :log warning ("DoH-Watchdog: primary unavailable, switched to backup -- " . $dohBackup)
                    }
                } else={
                    # Only now does it make sense to find out whether the
                    # internet is up at all. During normal operation the ping
                    # is never performed.
                    :local netUp false
                    :do {
                        :if ([/ping $pingTarget count=3 interval=200ms] > 0) do={ :set netUp true }
                    } on-error={ :set netUp false }

                    :if ($netUp) do={
                        :set dohFailCount ($dohFailCount + 1)
                        :log warning ("DoH-Watchdog: both DoH servers unavailable (" . \
                            [:tostr $dohFailCount] . "/" . [:tostr $failLimit] . ")")
                        :if (($dohFailCount >= $failLimit) and ($cur != "")) do={
                            /ip dns set use-doh-server=""
                            /ip dns cache flush
                            :log error "DoH-Watchdog: DoH disabled, falling back to plain DNS."
                            # Optional notification (careful: the cache has just been flushed):
                            # /tool fetch url="https://api.telegram.org/bot<TOKEN>/sendMessage?chat_id=<ID>&text=MikroTik_DoH_outage" output=none
                        }
                    } else={
                        :log warning "DoH-Watchdog: internet outage, DoH configuration unchanged."
                    }
                }
            }
        }
    }

# =============================================================================
# 6) Scheduler
# =============================================================================
/system scheduler add \
    name=schedule-check-doh \
    interval=5m \
    start-time=startup \
    on-event="/system script run check-doh" \
    policy=read,write,test \
    comment="DoH watchdog"

# =============================================================================
# 7) First run -- turns DoH on if the test passes
# =============================================================================
/system script run check-doh

# =============================================================================
# 8) Resulting state
#    CAUTION: [...] is NOT EXPANDED inside quotes -- concatenation via "." required
# =============================================================================
:log info ("DoH-Setup: servers = "         . [:tostr [/ip dns get servers]])
:log info ("DoH-Setup: use-doh-server = "  . [:tostr [/ip dns get use-doh-server]])
:log info ("DoH-Setup: verify-doh-cert = " . [:tostr [/ip dns get verify-doh-cert]])
:log info "DoH-Setup: done."
