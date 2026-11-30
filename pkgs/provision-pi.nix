# Writes a Raspberry Pi's SD image to a card and puts on it what the image
# must not hold: the SSH host key, read from 1Password.
{
  lib,
  writeShellApplication,
  coreutils,
  e2fsprogs,
  gnugrep,
  gnused,
  jq,
  openssh,
  parted,
  ssh-to-age,
  systemd,
  util-linux,
  zstd,

  host,
  # The directory system.build.sdImage makes, or an .img.zst file.
  image,
  # The host's sops file, or null: the key has to be one it is encrypted for.
  secrets,
}:
writeShellApplication {
  name = "provision-${host}";
  runtimeInputs = [
    coreutils
    e2fsprogs
    gnugrep
    gnused
    jq
    openssh
    parted
    ssh-to-age
    systemd
    util-linux
    zstd
  ];
  text = ''
    usage() {
      cat <<EOF
    Usage: provision-${host} [--yes] [--fixed-disk] <card> <1password-item>

      <card>            the SD card, as a whole disk: /dev/sdb, /dev/mmcblk0
      <1password-item>  the SSH Key item holding ${host}'s host key: op://<vault>/<item>
      --yes             do not ask to type the card's name
      --fixed-disk      write to a disk that is not removable

    Everything on the card is erased. Needs the 1Password CLI, signed in. The
    item may be in any of the accounts it is signed in to.
    EOF
    }

    die() {
      echo "provision-${host}: $*" >&2
      exit 1
    }

    yes=
    fixedDisk=
    while [ $# -gt 0 ]; do
      case $1 in
        --yes) yes=1 ;;
        --fixed-disk) fixedDisk=1 ;;
        *) break ;;
      esac
      shift
    done
    if [ $# -ne 2 ]; then
      usage
      exit 1
    fi
    card=$1
    item=''${2%/}

    # sudo may reset PATH, and the tools have to be the ones packaged here.
    as_root() {
      if [ "$(id -u)" = 0 ]; then "$@"; else sudo env "PATH=$PATH" "$@"; fi
    }

    image=${image}
    [ -d "$image" ] && image=$(echo "$image"/sd-image/*.img.zst)
    [ -f "$image" ] || die "no image at $image"

    [ -b "$card" ] || die "$card is not a block device"
    [ "$(lsblk -dno TYPE "$card")" = disk ] || die "$card is a partition, not a whole disk"
    mounts=$(lsblk -no MOUNTPOINTS "$card") || die "cannot tell whether $card is in use"
    [ -z "''${mounts//[[:space:]]/}" ] || die "$card is in use: unmount it first"
    read -r removable hotplug transport < <(lsblk -dno RM,HOTPLUG,TRAN "$card") ||
      die "cannot tell what kind of disk $card is"
    if [ "$removable" != 1 ] && [ "$hotplug" != 1 ] && [[ ! ''${transport:-} =~ ^(usb|mmc)$ ]]; then
      [ -n "$fixedDisk" ] || die "$card is not a removable disk: pass --fixed-disk if it is the one to erase"
    fi

    command -v op >/dev/null || die "the 1Password CLI, op, is not on PATH"

    # Check the key before writing anything; it only ever sits in memory.
    umask 077
    work=$(mktemp -d -p "''${XDG_RUNTIME_DIR:-/dev/shm}")
    mnt=$work/mnt
    cleanup() {
      if mountpoint -q "$mnt"; then as_root umount "$mnt"; fi
      rm -rf "$work"
    }
    trap cleanup EXIT

    read_key() {
      op read "$@" "$item/private_key?ssh-format=openssh" >"$work/key" 2>>"$work/op-errors"
    }
    read_key_from_another_account() {
      local account
      while read -r account <&3; do
        if read_key --account "$account"; then return; fi
      done 3< <(op account list --format=json 2>>"$work/op-errors" | jq -r '.[].account_uuid')
      return 1
    }
    if ! read_key && ! read_key_from_another_account; then
      cat "$work/op-errors" >&2
      die "cannot read the private key of $item in any 1Password account"
    fi
    ssh-keygen -y -f "$work/key" >"$work/key.pub" || die "$item does not hold an SSH private key"
    grep -q '^ssh-ed25519 ' "$work/key.pub" || die "the key of $item is not an Ed25519 key"
    ${lib.optionalString (secrets != null) ''
      recipient=$(ssh-to-age <"$work/key.pub")
      grep -q "recipient: $recipient\$" ${secrets} ||
        die "the key of $item is $recipient, which ${host}'s secrets are not encrypted for: pass the item of ${host}'s host key, or add that recipient to .sops.yaml and run sops updatekeys secrets/${host}.yaml"
    ''}

    echo "About to erase:"
    lsblk -dno NAME,SIZE,TRAN,MODEL "$card"
    if [ -z "$yes" ]; then
      read -r -p "Type $card to go on: " answer </dev/tty
      [ "$answer" = "$card" ] || die "not confirmed"
    fi

    echo "Writing the image..."
    zstd -dc "$image" | as_root dd of="$card" bs=4M conv=fsync status=progress
    as_root partprobe "$card"
    as_root udevadm settle

    root=$(lsblk -lnpo NAME "$card" | sed -n 3p)
    [ -b "$root" ] || die "no second partition on the card"

    # The image's root is packed full. Growing it now, as the Pi would on its
    # first boot, leaves room for the files.
    echo ",+" | as_root sfdisk --no-reread -N 2 "$card" >/dev/null
    as_root partprobe "$card"
    as_root udevadm settle
    as_root e2fsck -fp "$root" || [ $? -le 2 ]
    as_root resize2fs "$root"

    mkdir "$mnt"
    as_root mount "$root" "$mnt"

    echo "Installing the host key..."
    as_root install -d -m 755 "$mnt/etc" "$mnt/etc/ssh"
    as_root install -m 600 -o 0 -g 0 "$work/key" "$mnt/etc/ssh/ssh_host_ed25519_key"
    as_root install -m 644 -o 0 -g 0 "$work/key.pub" "$mnt/etc/ssh/ssh_host_ed25519_key.pub"

    as_root umount "$mnt"
    sync
    echo "Done. The card is ready for ${host}."
  '';
}
