(define-module (configs installer)
  #:use-module ((gnu packages base) #:select (gnu-make))
  #:use-module (gnu packages rsync)
  #:use-module (gnu packages tmux)
  #:use-module (gnu packages version-control)
  #:use-module (gnu packages vim)
  #:use-module (gnu system)
  #:use-module (gnu system install)
  #:use-module (gnu system linux-initrd)
  #:use-module (nonguix transformations)
  #:export (installer-os))

;;; Guix installer image with the regular Linux kernel and firmware, built
;;; from the pinned channels.  Build it with `make installer/image'.
;;;
;;; This is nonguix's own `installation-os-nonfree' with one difference: that
;;; one builds the newest guix and nonguix from their master branches into the
;;; image, whatever the lock file says.  Leaving #:guix-source? off keeps the
;;; image pinned and much quicker to build.  The nonguix channel, signing key
;;; and substitute server are still set up on the running installer.

(define installer-os
  ((compose (nonguix-transformation-guix)
            ;; nonguix notes that microcode-initrd makes the live image
            ;; unbootable, so use the plain one, as it does.
            (nonguix-transformation-linux #:initrd base-initrd))
   (operating-system
     (inherit installation-os)
     (packages
      (append (list git gnu-make neovim rsync tmux)
              (operating-system-packages installation-os))))))

installer-os
