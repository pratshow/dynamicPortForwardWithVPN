# Introduction
I needed Deluge (a bit torrent client) to automatically pick up protonVPN's new provided forwarded port without manual intervention. This eliminates manual configuration every time you disconnect from ProtonVPN making it a convenient solution for long term hosting of a bittorrent client with ProtonVPN.

This is a script and systemctl rule to dynamically update Deluge's new forwarded Port from the one provided from ProtonVPN automatically.
This guide also uses a separate user `deluge` to manage the Deluge instance.

**Once set up**, forwarded ports are updated dynamically whenever ProtonVPN refreshes them, Deluge switches ports automatically, and firewall rules adjust themselves.  
This entire setup survives reboots and avoids running Deluge under your personal user.

## Note
Throughout this guide when I mention `1000` in system paths for the UID please replace this with your UID if it differs by running `id -u yourusername`

This guide assumes you are using ProtonVPN but this could be adapted to any other VPN provider that has port forwarding capabilites. You would need to update the `VPN_IF` in the `addFireWallPortForward.sh` script to match your network interface name. You'd also need to find where your forwarded port is and grab that, updating it in the same `addFireWallPortForward.sh` file. ProtonVPN stores this port number in the file `/run/user/1000/Proton/VPN/forwarded_port`. Also update the `PathChanged` in the service file `deluge-pf-update.path` to watch a different file for your port. Finally also update `Environment=VPN_INTERFACE` in the `deluge-pf-update.service` to match your interface.


## Quickstart
1. Clone this repo or download the files manually.
2. Place `deluge-pf-update.path` and `deluge-pf-update.service` in `/etc/systemd/system`
3. Place `addFireWallPortForward.sh` in `/usr/local/sbin/` and make it executable `chmod +x addFireWallPortForward.sh`. Alternatively store this where ever you'd like and update the `ExecStart` in the service file `deluge-pf-update.service`.
4. Place the `override.conf` file in `/etc/systemd/system/deluged.service.d` (Create the path if it's not made.)
5. Replace 1000 with your UID — run: `id -u yourusername` in the following places:
 - `Environment=PF_FILE=/run/user/1000/Proton/VPN/forwarded_port` 
 - Same for `PathChanged=` in the `.path` file.
 - If your ID returns 1000 (default) then you don't need to update this
6. [Create a `deluge` user, update `lib/systemd/system/deluged.service` and start the service.](#2-deluge-system-user-and-daemon)
7. Update Deluge GUI settings.
  - Disable “Random Port”
  - Set the Incoming/Outgoing Interface to `proton0`
8. Start the service
 - `sudo systemctl daemon-reload`
 - `sudo systemctl enable deluged`
 - `sudo systemctl start deluged`


## 1. Systemd Unit Files
Put `deluge-pf-update.path` and `deluge-pf-update.service` in `/etc/systemd/system`
These trigger the port forwarding script whenever the ProtonVPN port file changes.

Ensure the path to `addFireWallPortForward.sh` is correct in the unit files.

Replace 1000 with your UID — run: `id -u yourusername` in the following places:
  - `Environment=PF_FILE=/run/user/1000/Proton/VPN/forwarded_port` in the `.service` file
  - Same for `PathChanged=` in the `.path` file.
If the ID returns 1000 (default) then you don't need to update this

Reload systemd after adding or editing:
```bash
sudo systemctl daemon-reload
```

Start/trigger manually for testing:
```bash
sudo systemctl daemon-reload
sudo systemctl start deluge-pf-update.service
sudo systemctl status deluge-pf-update.service
```

## 2. Deluge System User and Daemon

Create a dedicated `deluge` system user:  `sudo adduser --system --group --home /var/lib/deluge deluge`

Place the `override.conf` file in `/etc/systemd/system/deluged.service.d` (Create the path if it's not made.)
Alternatively, update your `/lib/systemd/system/deluged.service` to run as `deluge`. Careful, this could be overridden if deluged is updated, `override.conf` is recommended 
```ini
[Service]
ExecStart=
# Optional: delays Deluged 30s on boot to allow VPN to connect first.
ExecStartPre=/bin/sleep 30
User=deluge
Group=deluge
ExecStart=/usr/bin/deluged -d -c /var/lib/deluged/config -l /var/log/deluged/daemon.log -L info
```

Start the service
```bash
sudo systemctl daemon-reload
sudo systemctl enable deluged
sudo systemctl start deluged
```

Always use the systemd daemon via `sudo systemctl start deluged` otherwise the deluge user's daemon may not see the same active torrents.

## 3. Script: Dynamic Firewall + Deluge Port Update
`addFireWallPortForward.sh` is the script that manages the firewall updates.
Place `addFireWallPortForward.sh` in `/usr/local/sbin/` and make it executable `chmod +x addFireWallPortForward.sh`.
This script:
- Reads the Proton forwarded port from `/run/user/1000/Proton/VPN/forwarded_port`
- Updates Deluge’s listening port via `deluge-console` as the `deluge` user    
- Rewrites iptables INPUT rules to allow TCP/UDP on that port over the VPN interface

## 4. Check / Trigger Commands
Check firewall rules:
```bash
sudo iptables -S INPUT
```
If the port is allowed you should see the forwarded port in your ip table.

Check Deluge port as `deluge`:
```bash
sudo -u deluge -H bash -lc '
      PASS=$(awk -F: '"'"'$1=="localclient"{print $2}'"'"' /var/lib/deluged/config/auth)
      PORT=$(grep -oE '"'"'"daemon_port"[[:space:]]*:[[:space:]]*[0-9]+'"'"' /var/lib/deluged/config/core.conf | grep -oE "[0-9]+")
      deluge-console -c /var/lib/deluged/config -s 127.0.0.1 -p "$PORT" -U localclient -P "$PASS" "config listen_ports"
    '
```
Same idea here, if the retunred listen_ports is the forwarded port it's working.

In the Deluge GUI:
- Disable “Random Port”
- Set the incoming port to match the forwarded one.
- Set the Incoming/Outgoing Interface to `proton0`

## Troubleshooting
### Drive Permissions
If you get errors relating to read/write permissions with the deluge user or personal user espeically with external drives. Check the permissions and update as needed. 
Mount external drives using `/etc/fstab` with the correct UID/GID. Example for exFAT:
```bash
/dev/disk/by-id/EXTERNAL_SSD  /media/USER/SSD\040Ext  exfat  nosuid,nodev,nofail,uid=129,gid=1000,fmask=0000,dmask=0000,x-gvfs-show  0  0
```

Give `deluge` access to the parent mountpoint:
```bash
sudo chmod 750 /media/USER
```

Or mount under a neutral location (e.g., `/mnt/EXTERNAL_SSD`) to avoid user home permission issues.

Test write access:
```bash
sudo -u deluge touch "/media/USER/EXTERNAL_SSD/.perm-test"
```

It must succeed before Deluge can download to that location.

## GUI Authentication issues
If you can’t log in via GUI after moving configs, copy the old `~/.config/deluge` contents to `/var/lib/deluged/config` and add your GUI user to the `auth` file:
`username:password:10`
Restart the daemon after any auth changes:
`sudo systemctl restart deluged`

## Useful Commands
**Trigger the port update manually**
```bash
sudo systemctl start deluge-pf-update.service
```

**Restart daemons**
```bash
sudo systemctl restart deluged # Restarts Deluge as Deluged
sudo systemctl restart deluge-pf-update.path
```

**Check active forwarded port in iptables**
```bash
sudo iptables -S INPUT | grep DELUGE_PF
```

**Check forwarded port from Proton**
```bash
cat /run/user/1000/Proton/VPN/forwarded_port
```

**Check currently listening ports**
```bash
sudo lsof -iTCP -sTCP:LISTEN -Pn | grep deluged
```
