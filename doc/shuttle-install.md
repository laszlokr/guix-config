# Installing Guix System on the HP Envy

Target: HP Envy x360 15-eu, x86_64, UEFI.
End state: Guix System (`hosts/shuttle.scm`) on Btrfs inside LUKS2, with the old
Manjaro and Pop!_OS partitions gone.

What was tested (22 December 2026, in a UEFI virtual machine with the channel
pins of that date): the installer image, the partitioning in step 5, and an
install and boot of a small system using this host's exact disk, bootloader and
hardening definitions.  The full `shuttle` system booted to its login screen in
a separate virtual machine without the encrypted disk.  Nothing has run
on the Envy itself yet, so Wi-Fi, graphics and suspend are still open.

Nothing is destroyed before step 5.  Steps marked **[box]** run on `box`,
**[old]** on the Envy as it is today, **[usb]** on the Envy booted from the
USB stick.

## 1. Before you start

- [ ] **Repair.**  Do the hinge and bottom-plate work first if it is close,
      since it opens the same case.
- [ ] **Two USB sticks**: one for the installer (it is erased), one for the
      offline key backup.

## 2. Back up the Envy **[old]**

The GPG signing key comes first.  Every Selvedge commit is signed with it, and
it cannot be recreated.  Plug in the backup stick, then:

```sh
KEY=D36160BF5AC4A0042A135EFE3EED170AF050DEB7
B=/media/$USER/BACKUP/envy          # adjust to where the stick is mounted
mkdir -p "$B"

gpg --list-secret-keys --keyid-format long
```

In that listing, `sec#` or `ssb#` means that secret part is **not** on this
machine, and `sec>` or `ssb>` means it is on a smartcard.  Plain `sec` and
`ssb` are the ones this export saves:

```sh
gpg --armor --export-secret-keys "$KEY" > "$B/gpg-secret.asc"
gpg --armor --export "$KEY"             > "$B/gpg-public.asc"
gpg --export-ownertrust                 > "$B/gpg-ownertrust.txt"
cp ~/.gnupg/openpgp-revocs.d/$KEY.rev "$B/" 2>/dev/null || echo "no revocation certificate"
cp -a ~/.ssh "$B/ssh" || rsync -rt ~/.ssh/ "$B/ssh/"
```

Prove the key backup works before trusting it:

```sh
T=$(mktemp -d) && chmod 700 "$T"
gpg --homedir "$T" --import "$B/gpg-secret.asc"
echo test | gpg --homedir "$T" --local-user "$KEY" --clearsign
gpgconf --homedir "$T" --kill all; rm -rf "$T"
```

You should be asked for the passphrase and see a signed message.  The exported
file is protected only by that passphrase, so keep the stick somewhere safe.

Then the rest.  List repositories with work that exists only here:

```sh
find ~ -name .git -prune 2>/dev/null | while read -r g; do
  r=$(dirname "$g")
  s=$(git -C "$r" status --porcelain 2>/dev/null | wc -l)
  u=$(git -C "$r" log --branches --not --remotes --oneline 2>/dev/null | wc -l)
  t=$(git -C "$r" stash list 2>/dev/null | wc -l)
  [ "$s$u$t" = 000 ] || echo "$r: $s uncommitted, $u unpushed, $t stashed"
done
```

Push what matters, then copy your home directory to box:

```sh
rsync -aHAX --info=progress2 --exclude .cache --exclude .local/share/containers \
      ~/ laszlokr@BOX_IP:envy-backup/
```

Mount the other distribution's partition as well (`lsblk -f` shows it) and copy
anything you want from its `/home`.  Also note the Wi-Fi card, so there is no
surprise in the installer:

```sh
lspci -nnk | grep -A3 -i network
```

## 3. Build the installer **[box]**

```sh
cd ~/guix-config
git pull
make installer/image
```

The last line printed is the image, `/gnu/store/…-image.iso`.  It has the
regular Linux kernel and firmware, so the Envy's Wi-Fi should work.

Build the Envy's system on box at the same time.  It checks the config, and the
installer can then fetch the result over your network instead of building it:

```sh
make shuttle/system/build
```

## 4. Write the stick and boot it **[box]**

```sh
lsblk -o NAME,SIZE,MODEL,TRAN          # find the stick; TRAN says usb
sudo dd if=/gnu/store/…-image.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

`/dev/sdX` is the whole stick, not a partition such as `/dev/sdX1`.

On the Envy, press **F10** at power-on and turn Secure Boot off, then press
**F9** and choose the stick.  When the graphical installer appears, press
**Ctrl-Alt-F3**, then Enter, for a root shell.

Get online.  Ethernet needs nothing; for Wi-Fi:

```sh
rfkill unblock all
connmanctl
  enable wifi
  scan wifi
  services
  agent on
  connect wifi_…_managed_psk
  quit
```

Installing over SSH from box lets you paste the commands below:

```sh
passwd                    # a temporary root password for the installer
herd start ssh-daemon
ip -brief address         # then, on box: ssh root@SHUTTLE_IP
```

## 5. Partition — this erases the drive **[usb]**

```sh
lsblk -o NAME,SIZE,MODEL,FSTYPE,LABEL
D=/dev/nvme0n1            # check against the listing
```

```sh
sgdisk --zap-all $D
sgdisk -n 1:0:+1G -t 1:ef00 -c 1:EFI  $D
sgdisk -n 2:0:0   -t 2:8309 -c 2:guix $D
partprobe $D

mkfs.fat -F 32 -n EFI ${D}p1
cryptsetup luksFormat --type luks2 --pbkdf pbkdf2 ${D}p2
cryptsetup open ${D}p2 cryptroot
mkfs.btrfs -L guix /dev/mapper/cryptroot
```

Keep `--pbkdf pbkdf2`.  GRUB unlocks this partition, and that is the key type
this setup was tested with.  GRUB uses a US keyboard layout, so choose a
passphrase you can type on one.

| Subvolume    | Mounted at    | Why it is separate                         |
|--------------|---------------|--------------------------------------------|
| `@`          | `/`           | system state, snapshotted                  |
| `@home`      | `/home`       | your files, snapshotted                    |
| `@gnu`       | `/gnu`        | the store; rebuildable, so not snapshotted |
| `@log`       | `/var/log`    | logs survive rolling back `@`              |
| `@snapshots` | `/.snapshots` | where snapshots go                         |
| `@swap`      | `/swap`       | swap file; cannot be snapshotted           |

```sh
mount /dev/mapper/cryptroot /mnt
for s in @ @home @gnu @log @snapshots @swap; do btrfs subvolume create /mnt/$s; done
umount /mnt

m() { mkdir -p "/mnt$2"; mount -o "noatime,compress=zstd,subvol=$1" /dev/mapper/cryptroot "/mnt$2"; }
m @ /
m @home /home
m @gnu /gnu
m @log /var/log
m @snapshots /.snapshots
m @swap /swap
mkdir -p /mnt/boot/efi && mount ${D}p1 /mnt/boot/efi

btrfs filesystem mkswapfile --size 16g /mnt/swap/swapfile
findmnt -R /mnt
```

16 GB of swap is for memory pressure.  Hibernation is not set up.

## 6. Fill in the UUIDs **[usb]**

```sh
herd start cow-store /mnt
mkdir -p /mnt/home/laszlokr && cd /mnt/home/laszlokr
git clone https://github.com/laszlokr/guix-config
cd guix-config

EFI=$(blkid -s UUID -o value ${D}p1)
LUKS=$(cryptsetup luksUUID ${D}p2)
sed -i "s/0000-0001/$EFI/; s/00000000-0000-0000-0000-000000000002/$LUKS/" \
    src/configs/hosts/shuttle.scm
git diff
```

The diff must show two changed lines.

## 7. Install **[usb]**

Keep Guix's download cache off the installer's RAM disk:

```sh
export XDG_CACHE_HOME=/mnt/var/tmp/guix-cache
mkdir -p "$XDG_CACHE_HOME"
```

Optional, and much faster: fetch from box, which built this system in step 3.

```sh
wget -qO- http://BOX_IP:3001/signing-key.pub | guix archive --authorize
S="--substitute-urls='http://BOX_IP:3001 https://bordeaux.guix.gnu.org https://substitutes.nonguix.org'"
```

Then:

```sh
make shuttle/system/init ${S:+SHUTTLE_SUBSTITUTE_URLS="$S" PULL_EXTRA_OPTIONS="$S"}
```

The first part, fetching the pinned channels, is quiet and slow.  If it stops
at a UUID error, recheck step 6.  When it finishes:

```sh
ls /mnt/boot/efi/EFI/Guix/grubx64.efi       # must exist
grep -m1 cryptomount /mnt/boot/grub/grub.cfg
rm -rf /mnt/var/tmp/guix-cache
umount -R /mnt && sync
reboot
```

Do not worry about closing `cryptroot`: the installer still holds it for
`cow-store` until the reboot.

## 8. First boot

GRUB asks for the disk passphrase before its menu appears, and that is the only
time you type it.  If the firmware
does not find Guix, press F9 and pick it there.

The initial password hash is in this public repository, so treat it as known to
everyone.  Log in as root on a text console (Ctrl-Alt-F3; root has no password
yet), and set both:

```sh
passwd
passwd laszlokr
chown -R laszlokr:users /home/laszlokr
```

On the first boot, Guix changes the owner of everything in the store before
`guix-daemon` starts.  Until that finishes, `guix` says it cannot connect; wait
until `sudo herd status guix-daemon` says it is running.

Log in as `laszlokr`, restore your keys and set up the home environment:

```sh
gpg --import /path/to/stick/envy/gpg-secret.asc
gpg --import-ownertrust /path/to/stick/envy/gpg-ownertrust.txt

cd ~/guix-config
make shuttle/home/reconfigure
git add src/configs/hosts/shuttle.scm && git commit -S -m "hosts/shuttle: real disk UUIDs"
```

To SSH into the laptop, add the public key of each machine you connect from.
The server accepts keys only, and the fresh system has none:

```sh
mkdir -p ~/.ssh && chmod 700 ~/.ssh
cat /path/to/other-machine.pub >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
```

If `authorized_keys` is in your backup, copying that file back is enough.

Copy the rest back from `box:envy-backup/` as you need it, and keep that copy
until you have used the new system for a while.

## 9. Update, and check the hardening

The pinned channels date from 24 August 2026.  Once the system works, move them
forward and reconfigure; if the result misbehaves, pick the previous generation
in the GRUB menu.

```sh
make -B rde/channels-lock.scm
make shuttle/system/reconfigure
```

`src/configs/hardening.scm` sets stricter kernel options, loads CPU microcode,
blocks incoming connections except SSH, and runs `guix-daemon` without root.
Check that each part arrived:

```sh
sudo dmesg | grep -i microcode                      # "Updated early" or a revision
grep . /sys/devices/system/cpu/vulnerabilities/*    # no line should say Vulnerable
sudo sysctl kernel.kptr_restrict                    # 2
sudo herd status nftables                           # running
ls -ld /gnu/store                                   # owned by guix-daemon, not root
```

What you may notice: `gdb -p` and `strace -p` need `sudo`, network printers are
no longer discovered automatically, and mobile broadband modems do not work.
Automatic service discovery (Avahi) and geoclue are removed as well.

## If it does not boot

Boot the stick again, then open and mount everything as in step 5, skipping
`sgdisk`, `mkfs`, `luksFormat`, `subvolume create` and `mkswapfile`.  Run steps
6 (only `herd start cow-store`) and 7 again.
