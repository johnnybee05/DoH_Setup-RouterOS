# #############################################################################
# Ultimate DoH Setup (DNS over HTTPS) with Advanced Watchdog
# Combination of automatic certificate download and production monitoring
# #############################################################################

:log info "Starting ultimate DoH script installation..."

# =============================================================================
# 1. Old Configuration Cleanup
# =============================================================================
:log info "Cleaning old configuration..."
:do {/system scheduler remove [find name="schedule-check-doh"]} on-error={}
:do {/system script remove [find name="check-doh"]} on-error={}

# =============================================================================
# 2. CA Certificate Download and Import
# =============================================================================
:log info "Downloading CA certificates..."
:local caDownloaded no

# Primary source (curl.se)
:do {
    /tool fetch url="https://curl.se/ca/cacert.pem" check-certificate=no dst-path="cacert.pem" mode=https
    :set caDownloaded yes
    } on-error={
        :log error "Cannot download CA certificate from curl.se. Trying fallback source (GitHub)..."
    }

# Fallback source (GitHub)
:if ($caDownloaded = no) do={
    :do {
        /tool fetch url="https://raw.githubusercontent.com/bagder/ca-bundle/master/ca-bundle.crt" check-certificate=no dst-path="cacert.pem" mode=https
        :set caDownloaded yes
    } on-error={
        :log error "Cannot download CA certificate from fallback source either."
    }
}

# Import and cleanup
:if ($caDownloaded = yes) do={
    :delay 3s
    :log info "Importing CA certificates into system..."
    :do {
        /certificate import file-name=cacert.pem passphrase=""
        :log info "CA certificates successfully imported."
    } on-error={
        :log error "Error importing CA certificate."
    }
    /file remove [find name="cacert.pem"]
    :log info "Temporary CA file deleted."
} else={
    :log warning "Continuing without CA certificate import - DoH validation may fail."
}

# =============================================================================
# 3. Initial DNS and Google DoH Setup
# =============================================================================
:log info "Setting default DNS and DoH..."
/ip dns set allow-remote-requests=yes servers=8.8.8.8,8.8.4.4 use-doh-server="https://dns.google/dns-query" verify-doh-cert=yes
:delay 1s

# =============================================================================
# 4. Production Watchdog Script Creation
# =============================================================================
:log info "Creating advanced monitoring script..."

/system script add \
    dont-require-permissions=yes \
    name=check-doh \
    policy=read,write,test \
    source={
        # A) Overlap protection (Zombie process prevention)
        :local scriptName "check-doh"
        :local jobs [/system script job find script=$scriptName]
        :if ([:len $jobs] > 1) do={
            :log error "DoH-Watchdog: Concurrent execution detected, terminating duplicate process."
            :error "Concurrent session."
        }

        # B) Time synchronization check (NTP)
        :if ([/system ntp client get status] != "synchronized") do={
            :log warning "DoH-Watchdog: NTP not synchronized, certificate validation will likely fail!"
        }

        # C) Connectivity check (Google with Cloudflare fallback)
        :local running no
        :do {
            /tool fetch url="https://dns.google" duration=5s check-certificate=yes-without-crl output=none
            :set running yes
        } on-error={
            # If Google fails, try testing Cloudflare
            :do {
                /tool fetch url="https://1.1.1.1" duration=5s check-certificate=yes-without-crl output=none
                :set running yes
            } on-error={ :set running no }
        }

        # D) Switching and maintenance logic
        :if ($running = yes) do={
            :if ([/ip dns get use-doh-server] = "") do={
                /ip dns set use-doh-server="https://dns.google/dns-query" verify-doh-cert=yes
                :log info "DoH-Watchdog: Connection restored, DoH activated."
            }
        } else={
            :if ([/ip dns get use-doh-server] != "") do={
                /ip dns set use-doh-server=""
                /ip dns cache flush
                :log warning "DoH-Watchdog: DoH unavailable! Disabled - fallback to classic DNS. Cache flushed."
                # Uncomment and configure the following line for Telegram notifications:
                # /tool fetch url="https://api.telegram.org/bot<TOKEN>/sendMessage?chat_id=<ID>&text=MikroTik_DoH_Vypadek" output=none
            }
        }
    }

# =============================================================================
# 5. Scheduler Creation
# =============================================================================
:log info "Creating execution scheduler..."
/system scheduler add interval=5m name=schedule-check-doh on-event=check-doh policy=read,write,test start-time=startup

# =============================================================================
# 6. Final Information
# =============================================================================
:log info "=== Final configuration status ==="
:log info "DNS servers: [/ip dns get servers]"
:log info "DoH server: [/ip dns get use-doh-server]"
:log info "Certificate validation: [/ip dns get verify-doh-cert]"
:log info "================================="
:
