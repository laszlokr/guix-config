(define-module (configs hosts shuttle)
  #:use-module (gnu bootloader)
  #:use-module (gnu bootloader grub)
  #:use-module (gnu services)
  #:use-module (gnu services ssh)
  #:use-module (gnu system file-systems)
  #:use-module (gnu system mapped-devices)
  #:use-module (guix gexp)
  #:use-module (rde features)
  #:use-module (rde features base)
  #:use-module (rde features system)
  #:use-module (rde features wm))

;;; HP Envy x360 15-eu, full Guix System.  Replaces the old
;;; Manjaro/Pop!_OS install that `mintsystem' stood for.
;;;
;;; See doc/shuttle-install.md for the partitioning and install procedure this
;;; definition matches.


;;; Storage layout
;;
;;   p1  FAT32                  /boot/efi
;;   p2  LUKS2 (PBKDF2) -> Btrfs ┬ @          /
;;                               ├ @home      /home
;;                               ├ @gnu       /gnu
;;                               ├ @log       /var/log
;;                               ├ @snapshots /.snapshots
;;                               └ @swap      /swap  (holds the swap file)
;;
;; The store and the logs get their own subvolumes so that snapshots of @ and
;; @home stay small: the store can be rebuilt from this repository.
;;
;; The LUKS key slot uses PBKDF2, because GRUB reads the kernel from the
;; encrypted store and has to unlock it first.  You type the passphrase once
;; per boot: GRUB hands the key on to the initrd.

;; Placeholders.  They evaluate and build, so the config can be checked
;; before the disk exists; `guix system init' run as root refuses to install
;; them, because it looks every UUID up on the real devices first.

(define %shuttle-efi-uuid
  ;; blkid -s UUID -o value /dev/nvme0n1p1
  (uuid "0000-0001" 'fat32))

(define %shuttle-luks-uuid
  ;; cryptsetup luksUUID /dev/nvme0n1p2 -- the container, not the Btrfs in it
  (uuid "00000000-0000-0000-0000-000000000002"))

(define shuttle-mapped-devices
  (list
   (mapped-device
    (source %shuttle-luks-uuid)
    (target "cryptroot")
    (type luks-device-mapping))))

;; Btrfs applies options such as compression to the whole file system, not per
;; subvolume, so every entry carries the same ones.  The swap file is exempt:
;; `btrfs filesystem mkswapfile' marks it no-copy-on-write, which also turns
;; compression off for it.
(define* (shuttle-subvolume name mount-point #:key needed-for-boot?)
  (file-system
   (mount-point mount-point)
   (device "/dev/mapper/cryptroot")
   (type "btrfs")
   (flags '(no-atime))
   (options (string-append "subvol=" name ",compress=zstd"))
   (needed-for-boot? needed-for-boot?)
   (dependencies shuttle-mapped-devices)))

(define shuttle-swap-file-system
  (shuttle-subvolume "@swap" "/swap"))

(define shuttle-file-systems
  (list
   (shuttle-subvolume "@" "/")
   (shuttle-subvolume "@gnu" "/gnu" #:needed-for-boot? #t)
   (shuttle-subvolume "@home" "/home")
   (shuttle-subvolume "@log" "/var/log")
   (shuttle-subvolume "@snapshots" "/.snapshots")
   shuttle-swap-file-system
   (file-system
    (mount-point "/boot/efi")
    (device %shuttle-efi-uuid)
    (type "vfat"))))

(define shuttle-swap-devices
  (list
   (swap-space
    (target "/swap/swapfile")
    (dependencies (list shuttle-swap-file-system)))))


;;; Bootloader
;;
;; Same approach as hosts/box.scm, where stock grub-efi left the machine at a
;; `grub rescue' prompt because its binary could not open the LUKS2 root: the
;; installer names the modules it needs explicitly.  The list here has btrfs
;; where box has ext2.  See doc/box-bootloader.md.

(define %shuttle-grub-modules
  "cryptodisk luks2 pbkdf2 gcry_rijndael gcry_sha256 gcry_sha512 btrfs part_gpt")

(define install-grub-efi/shuttle
  #~(lambda (bootloader efi-dir mount-point)
      ;; Nothing useful to do when generating a disk image.
      (when efi-dir
        (let ((grub-install (string-append bootloader "/sbin/grub-install"))
              (install-dir (string-append mount-point "/boot"))
              (target-esp (if (file-exists? (string-append mount-point efi-dir))
                              (string-append mount-point efi-dir)
                              efi-dir)))
          (setenv "GRUB_ENABLE_CRYPTODISK" "y")
          (invoke/quiet grub-install "--bootloader-id=Guix"
                        "--boot-directory" install-dir
                        "--efi-directory" target-esp
                        (string-append "--modules=" #$%shuttle-grub-modules))))))

(define shuttle-bootloader-configuration
  (bootloader-configuration
   (bootloader
    (bootloader
     (inherit grub-efi-bootloader)
     (name 'grub-efi-cryptodisk)
     (installer install-grub-efi/shuttle)))
   (targets (list "/boot/efi"))))


;;; Host-specific features

(define-public %shuttle-features
  (list
   (feature-host-info
    #:host-name "shuttle"
    #:timezone "Europe/Zurich")
   (feature-bootloader
    #:bootloader-configuration shuttle-bootloader-configuration)
   (feature-file-systems
    #:file-systems shuttle-file-systems
    #:mapped-devices shuttle-mapped-devices
    #:swap-devices shuttle-swap-devices)
   (feature-custom-services
    #:system-services
    (list
     (service openssh-service-type
              (openssh-configuration
               (password-authentication? #f)
               (permit-root-login 'prohibit-password)))))
   ;; The shared sway config in users/laszlokr.scm describes box's desk: it
   ;; turns HDMI-A-1 to portrait.  These profiles set an external screen on
   ;; the Envy's HDMI port back to landscape.
   (feature-kanshi
    #:extra-config
    `((profile laptop ((output eDP-1 enable)))
      (profile docked ((output eDP-1 enable)
                       (output HDMI-A-1 enable transform normal)))))))
