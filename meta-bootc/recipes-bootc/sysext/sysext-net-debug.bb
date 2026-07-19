SUMMARY = "systemd-sysext extension: network debugging tools"
DESCRIPTION = "On-target network debugging bundle: packet capture (tcpdump), \
PHY/link diagnostics (ethtool -- link-speed negotiation is a real failure \
mode on embedded boards), throughput testing (iperf3), the socket \
swiss-army knife (socat), and combined traceroute/ping path analysis \
(mtr). Heavier optional tools (nmap, tcpreplay) are deliberately left \
out; add them locally if an investigation needs them."

LICENSE = "MIT"

inherit bootc-sysext-image

IMAGE_INSTALL = "\
    tcpdump \
    ethtool \
    iperf3 \
    socat \
    mtr \
"
