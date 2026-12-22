(define-module (configs hardening)
  #:use-module (gnu services)
  #:use-module (gnu services avahi)
  #:use-module (gnu services base)
  #:use-module (gnu services desktop)
  #:use-module (gnu services networking)
  #:use-module (gnu services sysctl)
  #:use-module (gnu system)
  #:use-module (guix gexp)
  #:use-module (nongnu packages linux)
  #:use-module (nongnu system linux-initrd)
  #:use-module (rde features system)
  #:use-module (srfi srfi-1)
  #:export (feature-hardened-kernel
            harden-operating-system))

;;; Low-maintenance hardening for an x86_64 desktop or laptop, in two parts:
;;;
;;;   (feature-hardened-kernel)      replaces the host's feature-kernel
;;;   (harden-operating-system os #:tcp-ports '(22))      wraps its system
;;;
;;; They are separate because rde computes the boot-related services before it
;;; hands over the operating-system.  Changing its initrd or kernel-arguments
;;; afterwards builds without complaint and has no effect, so those have to go
;;; in through a feature.
;;;
;;; Mostly after Franz Geffke, "Stepping Up Guix System Security",
;;; <https://gofranz.com/blog/stepping-up-guix-system-security/>.

;; Do not add a setting that disables unprivileged user namespaces here: the
;; unprivileged guix-daemon and rootless Podman both depend on them.
(define %hardened-sysctl-settings
  '(("kernel.dmesg_restrict" . "1")
    ("kernel.kptr_restrict" . "2")
    ;; gdb -p and strace -p on a process you did not start need sudo.
    ("kernel.yama.ptrace_scope" . "1")
    ("kernel.kexec_load_disabled" . "1")
    ("kernel.unprivileged_bpf_disabled" . "1")
    ("net.core.bpf_jit_harden" . "2")
    ("kernel.perf_event_paranoid" . "3")
    ("kernel.io_uring_disabled" . "2")
    ("kernel.sysrq" . "0")
    ("dev.tty.ldisc_autoload" . "0")
    ("fs.protected_fifos" . "2")
    ("fs.protected_regular" . "2")
    ;; Loose mode (2).  Strict mode (1) drops legitimate replies when a VPN
    ;; or a second network interface is up.
    ("net.ipv4.conf.all.rp_filter" . "2")
    ("net.ipv4.conf.default.rp_filter" . "2")
    ("net.ipv4.conf.all.accept_redirects" . "0")
    ("net.ipv4.conf.default.accept_redirects" . "0")
    ("net.ipv6.conf.all.accept_redirects" . "0")
    ("net.ipv6.conf.default.accept_redirects" . "0")
    ("net.ipv4.conf.all.send_redirects" . "0")
    ("net.ipv4.conf.default.send_redirects" . "0")
    ("net.ipv4.conf.all.accept_source_route" . "0")
    ("net.ipv4.conf.default.accept_source_route" . "0")
    ("net.ipv6.conf.all.accept_source_route" . "0")
    ("net.ipv4.tcp_syncookies" . "1")
    ("net.ipv4.icmp_echo_ignore_broadcasts" . "1")))

(define %hardened-kernel-arguments
  '("slab_nomerge"
    "randomize_kstack_offset=on"
    "page_alloc.shuffle=1"
    "init_on_alloc=1"
    "proc_mem.force_override=never"))

;; The microcode updates carry about half of the fixes for Spectre-class CPU
;; bugs; the plain initrd leaves them out.
(define (feature-hardened-kernel)
  (feature-kernel
   #:kernel linux
   #:firmware (list linux-firmware)
   #:initrd microcode-initrd
   #:kernel-arguments %hardened-kernel-arguments))

(define (unwanted-service? service)
  (memq (service-kind service)
        (list
         ;; Sends nearby Wi-Fi networks to a location service.
         geoclue-service-type
         ;; Announces the machine on every network it joins.
         avahi-service-type
         ;; Mobile broadband.  Probes USB serial devices as root.
         modem-manager-service-type
         usb-modeswitch-service-type)))

(define (firewall-ruleset tcp-ports)
  "Return an nftables ruleset that refuses incoming connections except on
TCP-PORTS, and keeps libvirt's default NAT network (virbr0) working."
  (plain-file "nftables.conf"
              (string-append "\
flush ruleset
table inet filter {
  chain input {
    type filter hook input priority filter; policy drop;
    ct state invalid drop
    ct state { established, related } accept
    iif lo accept

    # Without these, IPv6 cannot resolve neighbours or find a router.
    icmpv6 type { destination-unreachable, packet-too-big, time-exceeded, parameter-problem, mld-listener-query, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept
    ip6 saddr fe80::/10 udp dport 546 accept

    # DHCP and DNS for libvirt guests.
    iifname \"virbr0\" udp dport { 53, 67 } accept
    iifname \"virbr0\" tcp dport 53 accept
"
                             (string-concatenate
                              (map (lambda (port)
                                     (format #f "\n    tcp dport ~a accept" port))
                                   tcp-ports))
                             "
  }
  chain forward {
    type filter hook forward priority filter; policy drop;
    ct state { established, related } accept
    iifname \"virbr0\" accept
  }
  chain output {
    type filter hook output priority filter; policy accept;
  }
}
")))

(define* (harden-operating-system os #:key (tcp-ports '()))
  "Return OS with stricter kernel settings, a firewall that only admits
TCP-PORTS, an unprivileged guix-daemon, and without network services a
personal machine rarely needs."
  (operating-system
    (inherit os)
    (services
     (cons
      (service nftables-service-type
               (nftables-configuration
                (ruleset (firewall-ruleset tcp-ports))))
      (modify-services (remove unwanted-service? (operating-system-user-services os))
        (sysctl-service-type
         config => (sysctl-configuration
                    (inherit config)
                    (settings
                     (append (sysctl-configuration-settings config)
                             %hardened-sysctl-settings))))
        (guix-service-type
         config => (guix-configuration
                    (inherit config)
                    (privileged? #f))))))))
