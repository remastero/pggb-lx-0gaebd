# PGGB for Linux: install script

`install_pggb.sh` installs PGGB from the PGGB for Linux kit (`pggb-linux-<version>.tar.gz`) as a system service that
runs as the user who runs the script.

## Get the kit

The newest kit is `pggb-linux-9.2.44.tar.gz`, a test build of 28 December 2026. The kit and its checksum file are
now on this repository's release page (release v9.2.44), so their download links have moved there. Download them
with the script into one folder, then check the kit:

```sh
curl -LO https://github.com/remastero/pggb-lx-0gaebd/releases/download/v9.2.44/pggb-linux-9.2.44.tar.gz
curl -LO https://github.com/remastero/pggb-lx-0gaebd/releases/download/v9.2.44/pggb-linux-9.2.44.tar.gz.sha256
curl -LO https://github.com/remastero/pggb-lx-0gaebd/raw/main/install_pggb.sh
sha256sum -c pggb-linux-9.2.44.tar.gz.sha256
```

`sha256sum` prints `pggb-linux-9.2.44.tar.gz: OK` when the kit is complete. Then install or update as below, with
`pggb-linux-9.2.44.tar.gz` in place of `pggb-linux-<version>.tar.gz`. An update keeps your settings, your license and
the Library.

What is new in this kit, and these steps on one page: https://remastero.github.io/pggb-lx-0gaebd/

## What it needs

- A 64-bit x86 computer running Linux with glibc 2.36 or newer and systemd.
- The kit file, `pggb-linux-<version>.tar.gz`.
- sudo. The script asks for your password once, at the start.

The script needs tar and gzip to unpack the kit. It installs them first if either is missing (with pacman, apt, dnf or
zypper). A minimal Fedora Server installation can lack tar.

ALSA's tools are installed by the script when they are missing: with pacman on Arch Linux (`pacman -S --needed
alsa-utils`), or with apt, dnf or zypper. On other systems it tells you what to install.

On Fedora and other systems where SELinux enforces, the script also installs `policycoreutils-python-utils` (for
`semanage`) when it is missing. With dnf, the PGGB Bridge's loopback module comes in `kernel-modules-extra`; the script
installs it for the running Linux when the module is missing.

## Install

Put the script next to the kit file. Then, as your normal user (not as root), one command:

```sh
chmod +x install_pggb.sh
./install_pggb.sh pggb-linux-<version>.tar.gz
```

The script:

- checks the computer first;
- asks for your password once (sudo), for everything below that needs it;
- unpacks PGGB into `~/pggb` (an existing `~/pggb` is moved aside to `~/pggb.old-<date-time>`);
- installs ALSA's tools if they are missing;
- sets up the PGGB Bridge (below);
- where SELinux enforces (Fedora and its kind): adds a rule that labels `~/pggb/bin` as system programs (`bin_t`),
  so that the service may start PGGB;
- when firewalld (Fedora's firewall) or ufw is active: opens TCP port 8180 for the web Remote, unless the firewall lets it in
  already;
- installs PGGB as the system service `pggb`, run as your user, and starts it now and at every boot
  (`sudo systemctl enable --now pggb`);
- writes what it added to its install record, `/var/lib/pggb/install.record`, for `--remove`;
- prints the PGGB Bridge's state and the web Remote's address.

The service runs as your user, so PGGB's settings, the Library and its logs stay in your home folder. It has the
`audio` group at every start, so no reboot is needed for it. Running the script again is safe: it repairs a setup left
half done.

Other ways to run it:

| Command | What it does |
|---|---|
| `./install_pggb.sh --direct-ethernet pggb-linux-<version>.tar.gz` | Install and start PGGB with Direct Ethernet (below). |
| `./install_pggb.sh --no-direct-ethernet pggb-linux-<version>.tar.gz` | Install and start PGGB without Direct Ethernet. |
| `./install_pggb.sh --no-bridge pggb-linux-<version>.tar.gz` | Install and start PGGB without setting up the PGGB Bridge. |
| `./install_pggb.sh --window pggb-linux-<version>.tar.gz` | Install with no service running: a PGGB service installed before is disabled and stopped, not removed, so `sudo systemctl enable --now pggb` brings it back. Start it from your desktop with `~/pggb/bin/pggb-launch --window` |
| `./install_pggb.sh --remove` | Remove what the script installed. PGGB's data stays (below). |
| `./install_pggb.sh --purge` | Remove what the script installed, then delete PGGB's data, after you confirm. |

Add `--dry-run` to any of these to see every action the script would take, with nothing changed. For example:
`./install_pggb.sh --dry-run --remove`

## Updating from a user-service install

Scripts before this one ran PGGB as a user service (`systemctl --user`). To move to the system service, run this
script with the new kit, as above. It stops the user service, disables it and removes its files, keeps your settings,
your license and the Library, and starts the system service in its place.

- `--boot` is no longer needed: the system service always starts at boot. The script accepts it and says so.
- If an older install turned on linger for your user (`loginctl enable-linger`, for the user service at boot), the
  script says so and leaves it on. PGGB no longer needs it. If nothing else of yours does, turn it off with
  `sudo loginctl disable-linger $USER`. `--remove` asks about it too.

## Every day

- Stop: `sudo systemctl stop pggb`
- Start: `sudo systemctl start pggb`
- Is it running: `systemctl status pggb`
- PGGB's output: `~/pggb/logs/pggb.out`

## Bit-perfect only (optional)

To make this PGGB a Bit-perfect server (every file plays exactly as it is, with no volume, EQ or upsampling), put
the line `bit_perfect_only=1` in `~/.config/pggb/pggb_server.ini`, then restart PGGB:

```sh
sudo systemctl restart pggb
```

The Remote then shows only what such a play uses. To turn it off, remove the line and restart PGGB the same way.

## Removing PGGB

```sh
./install_pggb.sh --remove
```

`--remove` undoes what the install record lists, and nothing else:

- the service: stopped, disabled and its file removed;
- the packages the script installed (on Arch, alsa-utils and the packages that came with it; on Fedora also
  kernel-modules-extra and policycoreutils-python-utils, when the script installed them), each only when nothing
  else on the computer needs it, as `pacman -Rns` decides; the same on Debian, Ubuntu, Fedora and openSUSE;
- the `audio` group, if the script made it, or your membership in it, if the script added you (`--window` only);
- the PGGB Bridge's files, and the loopback module if the script loaded it (when a player holds the card, the card
  goes at the next start instead);
- the SELinux rule and the firewalld or ufw port, if the script added them (a port the firewall let in before stays open);
- `~/pggb` (with its output file, `logs/pggb.out`) and each older copy, `~/pggb.old-<date-time>`;
- the install record itself.

If PGGB is running from `~/pggb` outside the service (started by hand), `--remove` names it and asks before it stops
it. It keeps PGGB's data (below).

```sh
./install_pggb.sh --purge
```

`--purge` does what `--remove` does, then deletes PGGB's data. First it lists each folder with its size and asks you
to type `yes`:

- `~/.config/pggb`: settings and license;
- `~/.local/share/pggb`: the Library's database and playlists, calibration, the EQ store, PGGB's own logs;
- `~/.cache/pggb`: waveform pictures;
- in `~/PGGB`, only what PGGB makes there: `tmp`, `temp`, `cache` and its `pggb_*.log` files. Anything else you keep in
  `~/PGGB` stays.

The license's activation on this computer goes with `~/.config/pggb`. Keep your email and activation code to activate
again: Register, on the Remote's License and About page, shows the code.

Neither `--remove` nor `--purge` touches your music, an output folder you chose, a Library backup folder you chose, or
anything that was on the computer before PGGB was installed (a package, a group membership, a loopback card of your
own). If a folder the script would delete holds something the kit did not put there, it names it and asks first.

An install made by an older script has no install record. `--remove` then says so, and asks before each item an older
script may have added: the service, the PGGB Bridge's files, `~/pggb` and each older copy, linger, your `audio`
membership and alsa-utils (which may also have been on the computer before PGGB). If you remove alsa-utils, it then
names the packages that came with it and are no longer needed, and asks before removing those too.

To see what the record lists: `cat /var/lib/pggb/install.record`

## Your data

The script never changes PGGB's data, and an update or `--remove` keeps it. Only `--purge` deletes it.

- `~/.local/share/pggb`: the Library (its database and playlists), calibration and the EQ store
- `~/.config/pggb`: settings and license
- `~/PGGB`: temporary files, cache and diagnostic logs
- `~/.cache/pggb`: waveform pictures

## The PGGB Bridge

With the PGGB Bridge, a music player on this computer plays into PGGB-Live, which processes its audio and plays it to
your DAC. The script sets it up on every install unless you give `--no-bridge`:

- ALSA's loopback card `PGGBBridge`, loaded now and at every boot;
- the device `pggb_bridge` ("PGGB Bridge") for players that list ALSA devices by name;
- a mark that keeps PulseAudio and PipeWire off the card, when either is installed.

To use it:

- In your player, choose the device `pggb_bridge` (PGGB Bridge), or `hw:CARD=PGGBBridge,DEV=0`. Do not choose
  `plughw:`, `default` or `dmix`: they can change the audio before PGGB gets it.
- In Roon, the PGGB Bridge shows as two ALSA devices, both named "Loopback PCM", with no other detail. Either one
  works: enable one of them and give it a name such as "PGGB Bridge" in Roon's settings for that device.
- In PGGB-Live, choose the input "Device Input (PGGB Bridge)", press Play, then start the player.

Notes:

- If you use ALSA's loopback card for something else, the script keeps your card, with its number and name, and makes
  the bridge a second one.
- When the script ends with "Reboot now", reboot: it says why. It does so when Linux was updated since the computer
  started, or when the loopback module is in use. With `--window`, it also does so when it added you to the `audio`
  group (a PGGB started from your desktop gets the group only after a reboot).
- `--remove` removes the PGGB Bridge's files.

## PGGB-Audio-Link (PAL) endpoints

A PGGB-Audio-Link (PAL) endpoint is the small program on the computer wired to your DAC, which PGGB plays to. The
endpoint for every system is in the table below.

Install the endpoint on the computer connected to your DAC. On Linux, download the file (in a terminal, `curl -LO`
with the file's link), then run its install line, which also updates an endpoint that is already installed.

| Endpoint computer | Download | Install or update |
|---|---|---|
| Windows: PGGB-Audio-Link Lite, ASIO only | [pggb-audio-link-asio-9.1.58-x86_64.exe](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pggb-audio-link-asio-9.1.58-x86_64.exe) | Run it on the Windows PC connected to your DAC; it needs no install. Type that PC's address in the PAL address box. |
| Mac: PGGB-Audio-Link Lite | [PGGB-Audio-Link-Lite-9.1.58.dmg](https://github.com/remastero/pggb-lx-0gaebd/raw/main/PGGB-Audio-Link-Lite-9.1.58.dmg) | Open the disk image and run PGGB-Audio-Link Lite; it needs no install. Type that Mac's address in the PAL address box. |
| Debian, Ubuntu and Raspberry Pi OS: Intel / AMD 64-bit | [pggb-audio-link_amd64.deb](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pggb-audio-link_amd64.deb) | `sudo apt install ./pggb-audio-link_amd64.deb` |
| Debian, Ubuntu and Raspberry Pi OS: ARM64 | [pggb-audio-link_arm64.deb](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pggb-audio-link_arm64.deb) | `sudo apt install ./pggb-audio-link_arm64.deb` |
| Fedora and other RPM systems: Intel / AMD 64-bit | [pggb-audio-link.x86_64.rpm](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pggb-audio-link.x86_64.rpm) | `sudo dnf install ./pggb-audio-link.x86_64.rpm` |
| Fedora and other RPM systems: ARM64 | [pggb-audio-link.aarch64.rpm](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pggb-audio-link.aarch64.rpm) | `sudo dnf install ./pggb-audio-link.aarch64.rpm` |
| Arch Linux: Intel / AMD 64-bit | [pggb-audio-link-x86_64.pkg.tar.zst](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pggb-audio-link-x86_64.pkg.tar.zst) | `sudo pacman -U ./pggb-audio-link-x86_64.pkg.tar.zst` |
| Arch Linux: ARM64 | [pggb-audio-link-aarch64.pkg.tar.zst](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pggb-audio-link-aarch64.pkg.tar.zst) | `sudo pacman -U ./pggb-audio-link-aarch64.pkg.tar.zst` |
| PAL OS: Raspberry Pi 5 | [pal-os-rpi5.img.xz](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pal-os-rpi5.img.xz) (checksum: [pal-os-rpi5-sha256.txt](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pal-os-rpi5-sha256.txt)) | Write it to a microSD card with Raspberry Pi Imager. |
| PAL OS: Raspberry Pi 4 | [pal-os-rpi4.img.xz](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pal-os-rpi4.img.xz) (checksum: [pal-os-rpi4-sha256.txt](https://github.com/remastero/pggb-lx-0gaebd/raw/main/pal-os-rpi4-sha256.txt)) | Write it to a microSD card with Raspberry Pi Imager. |

- You can keep using an older endpoint. To play from memory (Prefetch), use the PAL endpoint supplied with
  PGGB 9.1.54 or newer.
- A Linux package creates the endpoint's user and folder, then starts its service, which starts again at every boot.
- In PGGB-Live, choose the output type PGGB-Audio-Link (PAL). PGGB finds endpoints on the network; if yours is not
  listed, type its address in "PAL host or address" (the Output devices gear panel, with PAL selected) and press
  Enter.

## Direct Ethernet (optional)

With Direct Ethernet, PGGB sends Bit-perfect streams to a PGGB-Audio-Link (PAL) endpoint as raw Ethernet frames when both
computers are wired to the same network and the endpoint supports it. Without Direct Ethernet, these streams use UDP.
Upsampled streams and Wi-Fi use TCP either way. The kit in this repository has it.

Direct Ethernet is off unless you request it. `--direct-ethernet` enables it: the service gets one extra network
permission, CAP_NET_RAW, to send raw Ethernet frames. It still runs under your user account.

- Updates keep your Direct Ethernet setting.
- `--no-direct-ethernet` disables it again. `--remove` removes it along with PGGB.
- PGGB's own switch, Allow Direct Ethernet, is with the PAL endpoint's settings and is on by default.
- A cable straight from this computer to the endpoint has no DHCP server: give both ends fixed addresses in the same
  range (for example 10.0.0.1 and 10.0.0.2, mask 255.255.255.0). PGGB looks for endpoints on every network port. If
  the endpoint is not listed, type its address in "PAL host or address" (the Output devices gear panel, with PAL
  selected) and press Enter. A firewall on this computer must allow UDP from the endpoint.
- PGGB started from your desktop with `--window` does not have this network permission, so Bit-perfect streams use UDP.
- With an older kit that has no Direct Ethernet, `--direct-ethernet` sets up the service but says that the kit has no
  Direct Ethernet: PGGB sends over UDP until you update to a kit that has it.

## The web Remote

Open `http://<this computer's address>:8180/` in a browser on the same network. The script prints the addresses PGGB
reports; later, `tail ~/pggb/logs/pggb.out` shows them again. When firewalld or ufw is active, the script opens TCP
port 8180 itself. With another firewall, allow TCP port 8180 from the local network.

A new install starts a 30-day trial. Activate it on the Remote's License and About page.

---

Script version 4.0.4, 26 December 2026.
