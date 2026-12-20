# AGENTS.md

Technical reference for this flake. User-facing steps live in
[README.md](README.md).

## Project memory

Long-lived context for people and agents, in this repo (and the same layout in
[argohome](https://github.com/tu-leminh/argohome) for cluster and app matters):

- `AGENTS.md` (this file): how the flake works and how to work in it. Keep it
  current; fix stale sections in the same PR that makes them stale.
- `docs/decisions/NNNN-title.md`: one file per decision that spans files or was
  debated: Context, Decision (and what was rejected), Consequences. Read the
  relevant ones before changing storage, boot or monitoring; don't reopen a
  settled decision without new facts. A change of mind gets a new record and
  marks the old one `Status: superseded by NNNN`.
- `docs/incidents/YYYY-MM-DD-title.md`: what broke, root cause, fix, lessons.
  Add one after any outage, data risk or misleading alert.
- The why of a single setting stays in a code comment; what changed stays in
  git history and PR text. Don't duplicate either.
- Both repos are public: no IP addresses, ports, exposure maps or secrets in
  docs, issues or PRs.

## Conventions

- KISS: prefer the simplest thing that works over clever abstractions.
- Fewer files grouped by functionality beats many small ones — split a file
  only when it holds genuinely unrelated concerns.
- Reuse existing modules/options instead of duplicating config.
- Comments are short and explain *why*, not what — the Nix itself should read
  clearly enough that a longer, obvious block is preferred over a terse,
  cryptic one.
- Shared configuration lives in `modules/`; hosts explicitly import each
  capability. NixOS-only display, hardware, and server policy remain host-local.
- A host adapts a shared module in one of four ways, best first: fill a typed
  option the module declares (`modules/home/vscode.nix` declares
  `executable`/`tunnelName`/`servicePath`); import only the capabilities it
  wants; set `_module.args.<key>` for a narrow override read as
  `config._module.args.<key> or <default>` (currently only
  `weztermFrontEnd`); or drop in a host-local file such as
  `xdg.configFile."xonsh/rc.d/…"`. Don't hardcode a machine fact in
  `modules/`, and don't add an untyped knob that no host sets.

## Purpose

One flake, three outputs:

- **`nixosConfigurations.installer`** — a minimal, bcachefs-enabled
  installation ISO.
- **`nixosConfigurations.homelab`** — the installed machine: a single
  bcachefs pool across 7 disks, GNOME with PaperWM tiling, and a single-node
  K3s cluster that bootstraps the private
  [argohome](https://github.com/tu-leminh/argohome) Argo CD GitOps stack.
- **`homeConfigurations."tu-le5@work-linux"`** — standalone home-manager (no
  NixOS) for an Ubuntu work laptop (nix as package manager + dotfiles): same
  shared user packages/dotfiles as homelab, no system-level config.

## Inputs / outputs

- Inputs: `nixpkgs` (nixos-unstable), `disko`, `home-manager`, `paperwm`
  (upstream's own flake, `inputs.nixpkgs.follows = "nixpkgs"`; there is no
  nixpkgs package for the PaperWM GNOME Shell extension, so this input
  packages it — see Desktop below).
- `nixosConfigurations.installer` → `.#iso` = `…build.isoImage`.
- `nixosConfigurations.homelab` (x86_64-linux, `stateVersion = "26.11"`).
- `homeConfigurations."tu-le5@work-linux"` (x86_64-linux).

## Layout

`hosts/` holds machine facts and `modules/` holds reusable NixOS and
Home Manager capabilities. Each host has only the applicable `nixos/` and
`home/` entrypoints. Outputs remain explicit in `flake.nix`.

```
hosts/
  homelab/nixos/default.nix  installed host composition; hostname and stateVersion
  homelab/nixos/installer.nix  homelab's bcachefs installation ISO
  homelab/nixos/storage.nix  standalone disko layout for the 7-disk pool
  homelab/nixos/storage-services.nix  pool tiering, boot wait, SMART, hot-plug, HDD APM and I/O scheduler
  homelab/nixos/fans.nix     quiet fan curves on the CPU temperature, in the fan chip
  homelab/nixos/k3s/         homelab-only K3s, Cilium, and Argo CD bootstrap
  homelab/home/default.nix   mt identity and selected shared home capabilities
  work-linux/home/default.nix  standalone Home Manager config for tu-le5
modules/
  nixos/                     base, GNOME + PaperWM, SSH, Home Manager integration
  home/                      base CLI tools plus GNOME/PaperWM and WezTerm capabilities
```

### Adding a machine

Create `hosts/<name>/nixos/default.nix` and/or `hosts/<name>/home/default.nix`,
import the selected capability modules, then add the explicit output in
`flake.nix`. Keep machine facts—identity, disks, IPs, hostname, and special
hardware—under `hosts/`.

## Storage

One bcachefs filesystem (`pool`) spans all seven devices, referenced by
`/dev/disk/by-id/*`. Device groups drive tiering:

| Group | Device | Role |
| --- | --- | --- |
| `pool.ssd.nvme0` | Crucial P3 2TB | ESP (`/boot`, FAT32 1G) + pool member |
| `pool.ssd.ssd0` | WD Blue 500GB | pool member |
| `pool.ssd.ssd1` | KingDian S280 120GB (mSATA) | pool member (added online 2026-12-16) |
| `pool.ssd.nvme1` | Samsung PM961 128GB | pool member (added online post-install) |
| `pool.hdd.hdd0`, `pool.hdd.hdd1` | HGST 1TB, WD 500GB (2.5" SATA) | pool members |
| `pool.hdd.hdd2` | HGST 10TB SAS, on the LSI HBA | pool member (added online 2026-12-02) |

Device labels are dot-hierarchical; a target matches every label under it, so
`pool.ssd` is the four SSDs and `pool` is every device (decision 0008: a
background target `none` falls back to the foreground target, so "stay where
it is" needs a target covering all devices). Tiering (decision 0001):
`metadata_target=pool.ssd`, `foreground_target=pool.ssd`,
`background_target=pool.hdd`, `promote_target=pool.ssd`.

Pool format args: `--metadata_target=pool.ssd --replicas=2 --gc_reserve_percent=5`.
The 5% is the kernel-minimum copygc reserve (default 8% held back ~490 GB on
this pool); runtime-tunable via `bcachefs set-fs-option`, no reformat needed.
No encryption or compression. Erasure coding is a runtime pool default with
per-directory exceptions (see below), not a format arg.

Subvolumes → mounts: `root`→`/`, `data/tier1..3`→`/data/tier1..3`.
`/var` is a plain dir in the root subvolume (no var subvolume in the layout —
its options are inode options, see below).

### Per-directory redundancy

`--replicas=2` is the format default; erasure coding is switched on pool-wide
at runtime (`set-fs-option --erasure_code=1`, persisted in the superblock), so
`/` and everything without its own override use 2 replicas + EC. `storage-services.nix`
runs a oneshot (`bcachefs-tiering`, versioned stamp
`/var/lib/bcachefs-tiering-v12.done`; bump the version to re-run after editing)
that sets that and the per-directory exceptions via
`bcachefs set-file-option`. They are inherited by new files and applied to
existing ones by background reconcile:

- `/data/tier1` → `--data_replicas=3` (3+2 with EC: survives 2 device losses)
- `/data/tier3` → `--data_replicas=1 --erasure_code=0`, foreground
  `pool.hdd`, `--background_target=pool`, `--promote_target=none`: bulk data
  is written to the HDDs; what spills onto the SSDs when the HDDs are full
  stays there (decisions 0001, 0008)
- `/var` → `--data_replicas=2 --erasure_code=0 --foreground_target=pool.ssd
  --background_target=pool.ssd` (~40G). It holds k3s's SQLite datastore, whose
  commits stall on the HDDs until k3s exits (tu-leminh/nix#4, and again on
  2026-11-24). EC is off because no three SSDs share a bucket size (two at
  2M, two at 1M), so a stripe can't form.

The unit also clears the overrides earlier layouts left on
`/var/lib/rancher`, `/var/lib/kubelet`, `/nix`, `/nix/store`, `/data/tier2`,
`/data/tier2/configs` and `/data/tier3/monitoring`.

Check what applied with `getfattr -d -m '^bcachefs' <path>`:
`bcachefs.*` are options set on that inode, `bcachefs_effective.*` what it
actually uses. `--remove-all` re-inherits down the tree but stops at children
with their own options, and on the read-only `/nix/store` bind mount
`set-file-option` fails per file but still exits 0, so the unit runs it in a
private namespace with the store remounted rw.


**Constraints / gotchas:**
- **Never add `--casefold`** — casefolded dirents break overlayfs, which is
  which k3s's stargz snapshotter mounts (see K3s section below). Off by default; recheck on bcachefs/kernel updates.
- **EC was dropped once** to cut write amplification on the slow/SMR HDDs
  (parity stripe RMW caused I/O stalls) and re-enabled as the pool default on
  2026-11-21, except tier3. If those stalls return, set
  `--erasure_code=0` on the affected directory and bump the stamp version.
- **`metadata_replicas` is filesystem-wide** (currently 2); there is no
  per-directory metadata redundancy, so tier1 cannot get its own metadata
  copies. Raising it pool-wide costs about 28G more on the SSDs.
- EC caps `data_replicas` at 3 (RAID6, 2 parity).
- Changing disks = edit `by-id` paths + labels in `hosts/homelab/nixos/storage.nix`
  and the `poolMembers` list in `storage-services.nix` (the boot wait).

### Disk health and boot

`storage-services.nix` also holds:

- **Boot:** the root mounts by the pool's UUID with `degraded=very`; an initrd
  unit first waits up to 30s for every member in `poolMembers`. The SAS HBA
  driver (`mpt3sas`) is in the initrd. systemd-boot keeps 10 generations with
  boot counting; `network.nix` adds initrd SSH for remote rescue. `/boot`
  exists only on the Crucial (decision 0006).
- **SMART:** smartd `DEVICESCAN`, one short self-test per disk on Sundays, no
  long tests (decision 0004). `smart-selftest-metrics` turns `smartctl -j`
  output into textfile metrics via `smart-selftest.jq` (ATA, NVMe and SAS) for
  argohome's Homepage disk tiles and alerts.
- **Hot-plug:** a udev rule posts "Disk added/removed" to ntfy topic `homelab`
  and rescans smartd; replayed events for attached pool members are ignored.
- **HDD APM:** `hdparm -B 254` on rotational SATA disks (decision 0005).
- **HDD I/O scheduler:** BFQ with queue depth 32 on every rotational disk, so a
  bulk reader or writer can't starve playback on the same disk (decision 0009).
- **Fans:** the CPU fan (header 2) and HDD fans (headers 4 and 5) all run the
  fan chip's own quiet curve on the CPU temperature; `fan-curves` writes the
  points at boot because the BIOS resets them. No software runs after that.
  The HDDs aren't measured by the chip; argohome alerts above 55 °C.

## Backup

Offsite backup is argohome's concern, not this flake's: argohome's
`apps/infra/backup` runs a daily CronJob that snapshots `/data/tier1` and
`/data/tier2` (read-only bcachefs snapshots), uploads one age-encrypted
archive to Cloudflare R2 within the free tier, and restores via a suspended
`r2-restore` CronJob (see its README). The R2 credentials live in OpenBao. The
former host-side Google Drive units (`backup.nix`) and the never-activated
`r2-backup.nix` were removed (nix#21); `wrangler` stays in the home packages
for managing the bucket.

## Network

`hosts/homelab/nixos/network.nix` sets a NetworkManager static profile on the
onboard NIC, matched by MAC rather than name (the `enpXs0` name follows the
PCI slot and moved from `enp6s0` to `enp7s0` after a hardware change):
`10.0.0.100/16`, gateway `10.0.0.1`, `ipv4.method = manual` (no DHCP). IPv6
is SLAAC with token `::100`, so the public address is always
`<ISP prefix>::100`, plus the ULA `fd0a:100::100` that k3s uses as its node
IPv6. WiFi and other links stay NM-managed.

> The argohome Cilium LB-IPAM pool lives in a separate range
> (`10.0.1.2-10.0.1.255`), so it never overlaps the node address. The router
> forwards inbound 80/443 directly to the Gateway's LB IP (`10.0.1.2`), which
> Cilium L2-announces; the Gateway (reverse proxy) lives on a virtual
> LB-IPAM address, not the node IP. There is no node-side DNAT anymore: the
> former `homelab-dnat` double-NAT broke the reply path (the LB answers with
> `src 10.0.1.2` while the router's NAT expected replies from `10.0.0.100`).

## System

- systemd-boot + EFI; `boot.supportedFilesystems = [ "bcachefs" ]` on
  `linuxPackages_latest` (homelab's `nixos/default.nix`) — bcachefs is pre-stable and its on-disk
  format tracks the kernel, so the installed system must run the same recent
  kernel as the installer that formatted the pool, or `/` won't mount.
- `hardware.enableRedistributableFirmware` on — amdgpu (GPU/Vulkan), Intel
  Bluetooth, iwlwifi, and r8169 NIC blobs.
- Firewall **off** (trusted home LAN) — so no k3s/Cilium port rules are needed.
- `root` and `mt` both have `initialPassword = " "` (change on first boot).
  `mt` is in `wheel` + `networkmanager`, login shell is bash (the NixOS
  default — nothing sets `shell` anymore).
- OpenSSH: `PermitRootLogin = no`, `PasswordAuthentication = true`.
- Timezone `Asia/Ho_Chi_Minh`.

## Desktop

GNOME is the session on both machines, with PaperWM tiling. Waybar, Fuzzel,
Mango, and Noctalia are gone — no bar, launcher, or control-center config
exists in the flake; GNOME's own top bar, overview, and quick settings are
what you get, so the previous Nord/blue theme is gone too.

PaperWM is a GNOME Shell extension with no nixpkgs package, so the `paperwm`
flake input packages it (its `shell-version` is 45–50 and homelab's pinned
nixpkgs ships GNOME Shell 50.x; a future bump past 50 means switching the
input to a versioned upstream branch). Only the GDM registration differs by
host, because each machine's GNOME is started differently:

- **homelab** — `modules/nixos/gnome.nix` puts the extension in
  `environment.systemPackages` (the system profile lands it in
  `/run/current-system/sw/share/gnome-shell/extensions`, where GNOME Shell
  looks) and enables it for every user through
  `programs.dconf.profiles.user.databases`.
- **work-linux** — `modules/home/gnome.nix` symlinks the same store path into
  `~/.local/share/gnome-shell/extensions/` and enables it via
  `dconf.settings`. GDM starts GNOME outside the Nix profile there, so
  `XDG_DATA_DIRS` can't be relied on; the user extension dir always is
  scanned.

The two files can't be merged: a NixOS module and a Home Manager module
can't share one file. Server-only GNOME policy (no sleep/idle, trimmed
background services) stays host-local in
`hosts/homelab/nixos/gnome-policy.nix` — it is deliberately not folded into
the shared capability, so a future NixOS desktop host doesn't inherit it.

`modules/home/gnome-keys.nix` (both hosts) carries Mango's keybindings over
via dconf: PaperWM actions, fixed 9 workspaces (Ctrl+N view, Alt+N move
window), launcher/screenshot/lock, and `Alt+Return` for WezTerm. PaperWM and
GNOME defaults that collide are cleared there. Mango-only features (layout
switching, gaps, minimize, pixel move/resize, float) have no equivalent.

Home Manager's Generic Linux target exposes Ubuntu's Mesa/EGL runtime to all
Nix GUI apps via `/run/opengl-driver`.

CLI/TUI tools (neovim, lazygit, superfile, claude-code, gh, codex, antigravity-ide,
opencode, uv, mise, btop, k9s, kubectl, helm, argocd, herdr, xonsh,
fzf) and chrome live in `modules/home/base.nix`, along with the shells and
zoxide wiring below; `allowUnfree` lives in `modules/nixos/base.nix`. `mise` is
installed without shell hooks, so use `mise exec -- …`/`mise run` or activate
it manually per shell.

### Shells: bash, xonsh, zoxide

`modules/home/base.nix` owns the shell setup for both machines:

- `programs.bash.enable` — GNOME Terminal is bash on both hosts. Enabling it
  also activates the `targets.genericLinux` hook that sources `nix.sh` and
  `hm-session-vars.sh`; that hook is `mkIf programs.bash.enable`, so on the
  Ubuntu laptop it was silently dead before this. Note HM takes full
  ownership of `~/.bashrc`, so the laptop needs a one-time
  `mv ~/.bashrc ~/.bashrc.backup` (see `README.md`).
- `xonsh` is only a WezTerm `default_prog`, never the system login shell.
- `programs.zoxide.enable` with default options: `z`/`zi` sit next to a normal
  `cd`, it is not aliased over it. The bash hook is automatic; there is no
  `enableXonshIntegration`, so `~/.xonshrc` is written by hand with upstream's
  `execx($(zoxide init xonsh), …)` and an absolute store path. `fzf` backs
  `zi`'s interactive picker.

Hosts add host-specific shell values as xonsh `rc.d` drop-ins
(`xdg.configFile."xonsh/rc.d/…"`) rather than editing `~/.xonshrc`, which the
shared module owns — that's where the `rebuild` alias lives.

## K3s + Cilium + Argo CD bootstrap

`hosts/homelab/nixos/k3s/default.nix`: `services.k3s` server with
`--disable=traefik --disable=servicelb --write-kubeconfig-mode=0644
--snapshotter=stargz --flannel-backend=none --disable-network-policy
--disable-kube-proxy --cluster-cidr=10.42.0.0/16,fd42:42::/56
--service-cidr=10.43.0.0/16,fd42:43::/112`. Flannel/kube-proxy/the bundled
Traefik+servicelb are all disabled because Cilium (below) replaces every one
of them - CNI, kube-proxy (eBPF), LoadBalancer, and ingress. Cluster/service
CIDRs are dual-stack: IPv4 + an internal-only ULA range (RFC 4193) for pod/
service IPv6 - unrelated to the LAN's real `/64`, which only backs
LB-IPAM/Gateway external addresses (see argohome's `apps/infra/network`).
`KUBECONFIG` is exported system-wide; host tools: `kubectl`,
`kubernetes-helm`, `argocd`, `k9s`.

`hosts/homelab/nixos/k3s/cilium.nix`: `homelab-cilium-bootstrap.service` (oneshot,
`RemainAfterExit`, after `k3s`, **before** `homelab-bootstrap`). Cilium *is*
the CNI, so no pod - including Argo CD's own - can schedule until it's
running; that's why this can't be GitOps-managed and must run first, unlike
the LB-IPAM pool/L2Announcement/Gateway/HTTPRoutes, which stay in argohome
(`apps/infra/network`). Idempotent (`kubectl apply` + `helm upgrade
--install`): installs the Gateway API CRDs, then Cilium itself with
`kubeProxyReplacement`, dual-stack, `l2announcements`, and `gatewayAPI` all
enabled, pointed at this node's own API server (`k8sServiceHost`/`Port`,
since kube-proxy's Service routing is gone).

`hosts/homelab/nixos/k3s/argocd.nix`: `homelab-bootstrap.service` (oneshot,
`RemainAfterExit`, after `k3s` + `network-online` + `homelab-cilium-bootstrap`,
and `requires` the latter - if Cilium bootstrap fails, this should too rather
than proceed against a brokenly-networked cluster). It is idempotent and
self-healing:

1. If `/home/mt/.ssh/id_ed25519` is missing → log a hint and exit 0 (so the box
   boots; re-run with `systemctl restart homelab-bootstrap` after copying it).
2. Wait for the API (`kubectl get --raw=/readyz`).
3. Install Argo CD only if `deploy/infra-argocd-server` doesn't exist yet —
   `helm upgrade --install infra-argocd argo/argo-cd -n infra --create-namespace`
   with `server.service.type=LoadBalancer` and `server.insecure=true`. Skipped
   once present so a re-run can't lose a server-side-apply ownership fight
   with Argo CD's own controller. (Argo CD lives in `infra` — argohome's
   `apps/core` and `apps/tailscale` were merged into `apps/infra`, one
   namespace for everything except `media`.)
4. Create the Argo CD repository Secret `repo-argohome` (label
   `argocd.argoproj.io/secret-type=repository`) from the SSH key —
   `url = git@github.com:tu-leminh/argohome.git`, no token.
5. Clone/pull argohome to `/var/lib/homelab/argohome` and
   `kubectl apply` `bootstrap/applicationset.yaml`.

After that Argo CD pulls argohome itself (~3 min poll); no host cron. Argo
CD's own LoadBalancer Service (and everything else's) sits Pending until
argohome's `apps/infra/network` syncs in and provides the `10.0.1.2-255` pool
IPs. The router forwards inbound 80/443 to the Gateway's LB IP (`10.0.1.2`)
so external traffic reaches Envoy; other inbound ports that were previously
covered by the old blanket DMZ to `10.0.0.100` need their own router
forwards (e.g. the q1/q2/q3 torrent NodePorts 31081-31083).

### Volume permissions

argohome's app config volumes are **static `hostPath` PVs** (storageClass
`local-storage`) backed by `/data/tier2/configs/<app>`. Two consequences that
bite pods running as a fixed non-root UID (autobrr, qui, seerr, sftpgo, slskd,
upbrr — all uid 1000):

- **`fsGroup` does nothing here.** Kubelet's `fsGroup` ownership management is
  skipped for `hostPath`/`local` volumes, so a pod-level `fsGroup: 1000` never
  chowns the mounted dir. (The `*arr` apps only work because their LinuxServer
  images start as root and chown the dir themselves via PUID/PGID.)
- **A kubelet `UMask` override doesn't help either** — it only affects dirs
  kubelet *auto-creates*, but these dirs are pre-created root:root `0755`.

Fix lives in argohome, not here: each affected chart's `deployment.yaml` runs a
root `initContainer` (`busybox`, `runAsUser: 0`) that `chown -R 1000:1000`s the
config mount before the app container starts. Add one whenever a new non-root
app gets a `hostPath`-backed config PVC.

## Secrets

No sops-nix/agenix wiring; credentials remain imperative or generated host
state, not in the flake:

- The argohome deploy key, placed by hand at `~/.ssh/id_ed25519`. Its public
  key must be a read-only Deploy key on the private argohome repo.
- The VS Code tunnel's GitHub token (`modules/home/vscode.nix`), created via
  an interactive `code tunnel user login` on each machine itself.

These are not restored automatically on reinstall; re-do each once. OpenBao is
entirely argohome's concern (it generates its own static-seal key into
`/data/tier1/openbao/data`, which argohome's R2 backup covers); nothing in
this flake touches it.

## Validation

```
nix eval .#nixosConfigurations.homelab.config.system.build.toplevel.drvPath
nix eval .#nixosConfigurations.installer.config.system.build.isoImage.drvPath
nix build .#iso
nix build .#homeConfigurations."tu-le5@work-linux".activationPackage
```
