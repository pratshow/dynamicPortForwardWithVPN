# deluge-proton-portforward

Keeps [Deluge](https://deluge-torrent.org/)'s listening port in sync with the port [Proton VPN](https://protonvpn.com/) forwards to you, and opens that port in your firewall. Whenever Proton gives you a new port, everything updates automatically.

- Deluge runs as **your user** (one config dir, one `auth` file, no extra accounts)
- Works with **iptables**, **firewalld**, or both
- Plain bash and systemd, nothing to build

## How it works

```
Proton writes the forwarded port to a file
  → deluge-pf-update.path notices the change
  → deluge-pf-update.service runs deluge-pf-update
      1. sets Deluge's listen port (deluge-console)
      2. swaps the iptables / firewalld rule for the new port
```

## Requirements

- Linux with systemd
- Deluge (daemon + console) and the Proton VPN app, installed
- `iptables` and/or `firewalld`
- Connected to a Proton **P2P server with Port Forwarding on**, so the port file exists (default: `/run/user/<uid>/Proton/VPN/forwarded_port`)

The installer checks these and tells you what's missing. It never installs anything itself.

## Install

Put all five files in one folder, then:

```bash
chmod +x install.sh
./install.sh
```

It asks for sudo itself. Options:

| Option | Default | Meaning |
|---|---|---|
| `--user NAME` | the user who ran sudo | User Deluge runs as |
| `--vpn-if IFACE` | `proton0` | VPN network interface (check with `ip link`) |
| `--pf-file PATH` | `/run/user/<uid>/Proton/VPN/forwarded_port` | Proton's port file |
| `--force` | off | Continue even if a check fails |

The installer will:
1. Stop any running `deluged`
2. Install `deluge-pf-update` to `/usr/local/bin`
3. Install the systemd units to `/etc/systemd/system`, filled in with your user and paths
4. Start `deluged` and the port watcher, then apply the current port

Then in the Deluge GUI, turn **Classic Mode off** so it connects to the daemon at `127.0.0.1:58846`.

## Usage

Nothing to do day to day. To check or trigger it by hand:

```bash
sudo systemctl start deluge-pf-update.service      # apply the current port now
journalctl -u deluge-pf-update -e                  # see what it did
cat /run/user/$(id -u)/Proton/VPN/forwarded_port   # Proton's port
deluge-console "config listen_ports"               # Deluge's port
sudo iptables -S INPUT | grep DELUGE_PF            # iptables rules (if used)
sudo firewall-cmd --list-ports                     # firewalld ports (if used)
```

## Optional: make Deluge VPN-only

Bind Deluge to the VPN interface so it can't send traffic if the VPN drops. Do this **before** the first start with your torrents loaded (stop `deluged` first):

```bash
sed -i 's/"listen_interface": "[^"]*"/"listen_interface": "proton0"/; s/"outgoing_interface": "[^"]*"/"outgoing_interface": "proton0"/' ~/.config/deluge/core.conf
```

Or use the GUI under Preferences → Network → Interface

![Deluge GUI settings for VPN only](https://github.com/pratshow/dynamicPortForwardWithVPN/blob/master/readmeImages/Deluge-GUI-Settings.png?raw=true)

Ensure that "Incoming Interface" and "Outgoing Interface" match your vpn interface. The "Incoming port" should be your forwarded port. Ensure "Random" is not selected.

Use your interface name from `ip link` if it isn't `proton0`. DNS lookups for trackers aren't covered by this.



## Troubleshooting

**Installer says the port file is missing or empty.** Connect to a P2P server with Port Forwarding enabled and wait a few seconds for a port to appear. If your Proton version stores the file elsewhere, use `--pf-file`.

**`deluged` exits immediately / "start-limit-hit".** Check `journalctl -u deluged -e` and `~/.config/deluge/deluged.log`. Usually it's running as the wrong user, for example a distro drop-in forcing a `deluge` user. Run `systemctl cat deluged` and make sure the final `User=` is yours. The installer overrides the known Arch one. After fixing: `sudo systemctl reset-failed deluged && sudo systemctl start deluged`.

**Port checker says the port is closed.**
- Test the VPN's IP, not your home IP, and use the number from Proton's port file.
- Confirm Deluge is listening: `sudo ss -ltnp | grep deluged`.
- Check whether firewalld is running (`systemctl is-active firewalld`). Its rules are separate from iptables, so the script opens the port there too. After `firewall-cmd --reload` or a firewalld restart, re-run `sudo systemctl start deluge-pf-update.service`.
- Check the interface name matches: `ip link`.

**`ERR: cannot reach deluged`.** The daemon isn't running, or it isn't using `~/.config/deluge`. Check `ps -o user,args -C deluged`; it should run as you with `-c ~/.config/deluge`.

**GUI login fails.** Turn Classic Mode off. The daemon and GUI must share `~/.config/deluge`, since `localclient` logs in using that folder's `auth` file. Restart `deluged` after changing `auth`.

## Uninstall

```bash
sudo systemctl disable --now deluge-pf-update.path deluged
sudo rm /etc/systemd/system/{deluge-pf-update.service,deluge-pf-update.path,deluged.service}
sudo rm -rf /etc/systemd/system/deluged.service.d /usr/local/bin/deluge-pf-update
sudo systemctl daemon-reload
```

If a `deluged.service.bak` exists in `/etc/systemd/system`, that's your previous unit. Remove leftover firewall rules with `sudo iptables -S INPUT | grep DELUGE_PF` (delete with `-D`) or `sudo firewall-cmd --remove-port=<port>/tcp --remove-port=<port>/udp`. Your Deluge config and torrents are untouched.
