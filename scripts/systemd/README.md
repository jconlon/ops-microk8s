# Ceph Object Storage Sync Services

Automated daily sync of media libraries to Ceph Object Storage (RGW).

## Available Services

1. **Music Sync** - Mirrors `~/Music` to the `music-library` bucket nightly at 00:00 (`ops media sync music`)
2. **Pictures Sync** - Mirrors `~/Pictures/pictures` to the `pictures` bucket nightly at 00:30 (`ops media sync pictures`)

These are syncs (mirrors), not backups. `~/Music` and `~/Pictures` have no restic backup today (excluded in dotfiles `restic-excludes.txt`); the buckets' 30-day versions are only an undo window for a bad sync. A real backup is planned in #208. Since #196 the units run `ops media sync <target>` (rclone, `scripts/media.nu`); the old mc scripts `sync-*-to-ceph.sh` are kept only for rollback.

---

## Pictures Sync Service

Automated daily sync of pictures library from `~/Pictures/pictures` to Ceph Object Storage.

### Quick Install

```bash
# Run the installation script
/home/jconlon/git/ops-microk8s/scripts/systemd/install-pictures-sync.sh
```

### Manual Installation

```bash
# Copy service and timer files to systemd directory
sudo cp /home/jconlon/git/ops-microk8s/scripts/systemd/pictures-sync.service /etc/systemd/system/
sudo cp /home/jconlon/git/ops-microk8s/scripts/systemd/pictures-sync.timer /etc/systemd/system/

# Create log file with proper permissions
sudo touch /var/log/pictures-sync.log
sudo chown jconlon:jconlon /var/log/pictures-sync.log

# Reload systemd to recognize new files
sudo systemctl daemon-reload

# Enable and start the timer
sudo systemctl enable pictures-sync.timer
sudo systemctl start pictures-sync.timer
```

### Management Commands

#### Check timer status
```bash
# See when the timer will run next
sudo systemctl status pictures-sync.timer
systemctl list-timers pictures-sync.timer
```

#### Check service status
```bash
# See last sync job status
sudo systemctl status pictures-sync.service
```

#### View logs
```bash
# View all sync logs
sudo journalctl -u pictures-sync.service

# Follow logs in real-time
sudo journalctl -u pictures-sync.service -f

# View log file directly
tail -f /var/log/pictures-sync.log
```

#### Manual sync
```bash
# Trigger sync immediately (without waiting for timer)
sudo systemctl start pictures-sync.service

# Watch logs while it runs
sudo journalctl -u pictures-sync.service -f
```

#### Disable/Stop
```bash
# Stop the timer (no more automatic syncs)
sudo systemctl stop pictures-sync.timer
sudo systemctl disable pictures-sync.timer

# Re-enable later
sudo systemctl enable pictures-sync.timer
sudo systemctl start pictures-sync.timer
```

### Schedule

- **Scheduled run**: Nightly at 00:30, ordered after music-sync if both are queued
- **Missed run**: If the system was off at 00:30, runs once at the next boot (`Persistent=true`)
- **Persistent**: Ensures sync happens even after system downtime

### Files

- **Service**: `/etc/systemd/system/pictures-sync.service` - Defines what to run
- **Timer**: `/etc/systemd/system/pictures-sync.timer` - Defines when to run
- **Command**: `ops media sync pictures` (`scripts/media.nu`, run through devbox) - Actual sync; one run at a time (flock). The old `scripts/sync-pictures-to-ceph.sh` is kept only for rollback
- **Log**: `/var/log/pictures-sync.log` - Sync output and errors

### Uninstall

```bash
# Stop and disable
sudo systemctl stop pictures-sync.timer
sudo systemctl disable pictures-sync.timer

# Remove files
sudo rm /etc/systemd/system/pictures-sync.service
sudo rm /etc/systemd/system/pictures-sync.timer

# Reload systemd
sudo systemctl daemon-reload
```

---

## Music Sync Service

Automated daily sync of music library from `~/Music` to Ceph Object Storage.

### Installation

```bash
# Copy service and timer files to systemd directory
sudo cp /home/jconlon/git/ops-microk8s/scripts/systemd/music-sync.service /etc/systemd/system/
sudo cp /home/jconlon/git/ops-microk8s/scripts/systemd/music-sync.timer /etc/systemd/system/

# Create log file with proper permissions
sudo touch /var/log/music-sync.log
sudo chown jconlon:jconlon /var/log/music-sync.log

# Reload systemd to recognize new files
sudo systemctl daemon-reload

# Enable and start the timer
sudo systemctl enable music-sync.timer
sudo systemctl start music-sync.timer
```

## Management Commands

### Check timer status
```bash
# See when the timer will run next
sudo systemctl status music-sync.timer
systemctl list-timers music-sync.timer
```

### Check service status
```bash
# See last sync job status
sudo systemctl status music-sync.service
```

### View logs
```bash
# View all sync logs
sudo journalctl -u music-sync.service

# Follow logs in real-time
sudo journalctl -u music-sync.service -f

# View log file directly
tail -f /var/log/music-sync.log
```

### Manual sync
```bash
# Trigger sync immediately (without waiting for timer)
sudo systemctl start music-sync.service

# Watch logs while it runs
sudo journalctl -u music-sync.service -f
```

### Disable/Stop
```bash
# Stop the timer (no more automatic syncs)
sudo systemctl stop music-sync.timer
sudo systemctl disable music-sync.timer

# Re-enable later
sudo systemctl enable music-sync.timer
sudo systemctl start music-sync.timer
```

## Schedule

- **Scheduled run**: Nightly at 00:00
- **Missed run**: If the system was off at 00:00, runs once at the next boot (`Persistent=true`)
- **Persistent**: Ensures sync happens even after system downtime

## Files

- **Service**: `/etc/systemd/system/music-sync.service` - Defines what to run
- **Timer**: `/etc/systemd/system/music-sync.timer` - Defines when to run
- **Command**: `ops media sync music` (`scripts/media.nu`, run through devbox) - Actual sync; one run at a time (flock). The old `scripts/sync-music-to-ceph.sh` is kept only for rollback
- **Log**: `/var/log/music-sync.log` - Sync output and errors

### Troubleshooting

#### Timer not running
```bash
# Check if timer is active
systemctl is-active music-sync.timer

# Check if timer is enabled
systemctl is-enabled music-sync.timer

# View timer details
systemctl show music-sync.timer
```

#### Service failing
```bash
# View recent failures
sudo journalctl -u music-sync.service --since today

# Test the sync manually (dry run changes nothing)
just media-sync music --dry-run
just media-check music
```

- **Exit status 75** = skipped: another run held the lock (`~/.cache/ops-media-<target>.lock`). It counts as a failure on purpose, so a skipped night shows up; the next night runs normally.

#### Check next scheduled run
```bash
systemctl list-timers --all | grep music-sync
```

### Uninstall

```bash
# Stop and disable
sudo systemctl stop music-sync.timer
sudo systemctl disable music-sync.timer

# Remove files
sudo rm /etc/systemd/system/music-sync.service
sudo rm /etc/systemd/system/music-sync.timer

# Reload systemd
sudo systemctl daemon-reload
```

---

## General Troubleshooting

### View all sync timers
```bash
# See both music and pictures sync schedules
systemctl list-timers | grep -E "music-sync|pictures-sync"
```

### Check Ceph RGW connectivity
```bash
# Verify mc can connect to ceph-rgw
mc ls ceph-rgw/

# Check specific buckets
mc du ceph-rgw/music-library
mc du ceph-rgw/pictures
```

### View all sync service logs
```bash
# Music sync logs
sudo journalctl -u music-sync.service --since today

# Pictures sync logs
sudo journalctl -u pictures-sync.service --since today

# Both combined
sudo journalctl -u music-sync.service -u pictures-sync.service --since today
```

### Test scripts manually
```bash
# Dry runs (change nothing), then the read-only comparison
just media-sync music --dry-run
just media-sync pictures --dry-run
just media-check

# Rollback only: the old mc scripts
/home/jconlon/git/ops-microk8s/scripts/sync-music-to-ceph.sh
/home/jconlon/git/ops-microk8s/scripts/sync-pictures-to-ceph.sh
```

---

## Alertmanager Desktop Notifications

Polls Alertmanager every 5 minutes and sends a `notify-send` desktop notification for
newly-firing and newly-resolved alerts (deduped by fingerprint — a still-firing alert
doesn't re-notify every poll). See `docs/kured.html`'s Prometheus Alert section for the
`KuredRebootStuck` alert this was originally built for; it applies to any alert in the
cluster, not just kured.

> **Different from the sync services above: this is a `systemd --user` unit, not a
> system unit.** `notify-send` needs the logged-in desktop session's D-Bus bus, which a
> system-level unit (`User=jconlon`) doesn't have without extra plumbing — `--user`
> units inherit it automatically. Install *without* sudo, as your normal user.

### Quick Install

```bash
/home/jconlon/git/ops-microk8s/scripts/systemd/install-alertmanager-notify.sh
```

### Manual Installation

```bash
mkdir -p ~/.config/systemd/user
cp /home/jconlon/git/ops-microk8s/scripts/systemd/alertmanager-notify.service ~/.config/systemd/user/
cp /home/jconlon/git/ops-microk8s/scripts/systemd/alertmanager-notify.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable alertmanager-notify.timer
systemctl --user restart alertmanager-notify.timer
```

After a change to either unit file in the repo, install again: the installed files are copies.

### Management Commands

```bash
# Timer status / next run
systemctl --user status alertmanager-notify.timer
# (an empty NEXT column means the timer is dead and no alerts are delivered)
systemctl --user list-timers alertmanager-notify.timer

# Trigger a check immediately
systemctl --user start alertmanager-notify.service

# Logs
journalctl --user -u alertmanager-notify.service -f

# Test the underlying script directly (bypasses systemd)
devbox run --config /home/jconlon/git/ops-microk8s -- alertmanager-notify

# Disable
systemctl --user disable --now alertmanager-notify.timer
```

### Files

- **Service/Timer**: `~/.config/systemd/user/alertmanager-notify.{service,timer}`
- **Script**: `scripts/alertmanager.nu` (`ops alertmanager notify`) — queries
  `https://alertmanager.verticon.com/api/v2/alerts`, filters out the `Watchdog`
  heartbeat, dedupes against `~/.cache/ops-microk8s/alertmanager-notified.json`
- **State**: `~/.cache/ops-microk8s/alertmanager-notified.json` — list of currently-tracked
  (already-notified) alert fingerprints; delete it to force re-notification of everything
  currently active
