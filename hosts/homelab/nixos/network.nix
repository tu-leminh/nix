# Static LAN on the onboard NIC (no DHCP). WiFi/other links stay NetworkManager-managed.
# The node owns 10.0.0.100/16; argohome's Cilium LB-IPAM pool lives in a
# separate 10.0.1.0/24 range (10.0.1.2-255), so there is no overlap with the
# node address. The router forwards 80/443 directly to the Gateway's LB IP
# (10.0.1.2), which Cilium L2-announces, so no node-side DNAT is needed.
# (The former homelab-dnat double-NAT broke the reply path: the LB answers
# with src 10.0.1.2 while the router's NAT expected replies from 10.0.0.100.)
{ config, ... }:
let
  # The NIC is matched by MAC, not name: its enpXs0 name follows the PCI slot,
  # which shifted after a hardware change (enp6s0 -> enp7s0) and left the
  # static profile unbound and the node on a DHCP address.
  lanMac = "00:e0:1f:bd:89:10";
in
{
  # Rescue SSH in the initrd: if the pool won't mount, log in as root with
  # mt's keys to fix it, then `systemctl default` to continue booting. A
  # separate port keeps its host key apart from the system's. The key lives outside the
  # store; create it once with
  #   ssh-keygen -t ed25519 -N "" -f /etc/secrets/initrd/ssh_host_ed25519_key
  boot.initrd.availableKernelModules = [ "r8169" ];
  boot.initrd.network = {
    enable = true;
    # Hand the NIC to NetworkManager clean, without the initrd's addresses.
    flushBeforeStage2 = true;
    ssh = {
      enable = true;
      port = 2222;
      authorizedKeys = config.users.users.mt.openssh.authorizedKeys.keys;
      hostKeys = [ "/etc/secrets/initrd/ssh_host_ed25519_key" ];
    };
  };
  boot.initrd.systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.MACAddress = lanMac;
      address = [ "10.0.0.100/16" "fd0a:100::100/64" ];
      gateway = [ "10.0.0.1" ];
      networkConfig.IPv6AcceptRA = true;
      ipv6AcceptRAConfig.Token = "static:::100";
    };
  };

  # Without this, NetworkManager races its own auto-created DHCP fallback
  # profile ("Wired connection 1") against the declarative "lan" profile at
  # boot and can win, leaving the node on a DHCP address instead of
  # 10.0.0.100 (breaking k3s's --node-ip and the Cilium LB pool).
  networking.networkmanager.settings.main.no-auto-default = "mac:${lanMac}";
  # The initrd network above leaves its addresses on the NIC, and NetworkManager
  # would adopt them as an external connection instead of activating "lan":
  # no SLAAC, so no public IPv6 address or default route. Make it take over.
  networking.networkmanager.settings."device-lan" = {
    match-device = "mac:${lanMac}";
    keep-configuration = "no";
  };

  # AdGuard default server (blocks ads/trackers) via systemd-resolved + DoT.
  # The lan profile sets no DNS, so resolved's global servers apply; the
  # fallbacks are used only if every AdGuard server is unreachable.
  networking.networkmanager.dns = "systemd-resolved";
  services.resolved = {
    enable = true;
    settings.Resolve = {
      DNS = [ "94.140.14.14" "94.140.15.15" "2a10:50c0::ad1:ff" "2a10:50c0::ad2:ff" ];
      FallbackDNS = [ "1.1.1.1" "8.8.8.8" ];
      DNSOverTLS = "yes";
    };
  };

  networking.networkmanager.ensureProfiles.profiles.lan = {
    connection = {
      id = "lan";
      type = "ethernet";
      autoconnect = true;
    };
    ethernet.mac-address = lanMac;
    ipv4 = {
      method = "manual"; # no DHCP
      address1 = "10.0.0.100/16,10.0.0.1";
    };
    # SLAAC from the ISP's /64 (dynamic prefix) plus a fixed ULA that k3s uses
    # as the node's IPv6 (--node-ip in ./k3s/default.nix), so the cluster's node
    # address never depends on the ISP prefix. Privacy (temporary) addresses
    # are off: k3s once registered one, and it went stale when it expired.
    # The token pins the SLAAC suffix so the public address is always
    # <ISP prefix>::100; a fully static GUA would break on a prefix change.
    ipv6 = {
      method = "auto";
      address1 = "fd0a:100::100/64";
      ip6-privacy = 0;
      addr-gen-mode = "eui64";
      token = "::100";
    };
  };
}
