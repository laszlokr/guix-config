;;; Loom, the Emacs-like window manager on river-loom, as an rde feature
;;; (Loom's Milestone 11).
;;;
;;; It adds a "loom" login session to greetd beside sway's: river-loom
;;; started with Loom as its window manager.  Sway stays the default;
;;; pick "loom" at the greeter to try it.
;;;
;;; Loom and river-loom come from Loom's own channel, built by a second,
;;; newer Guix (an inferior): river-loom needs river 0.5.1, zig 0.16 and
;;; wlroots 0.20, which the Guix pinned in rde/channels-lock.scm does not
;;; have yet (it has river 0.3.12).  Nothing else in this config moves.
;;; When the main pin is new enough, add Loom's channel to
;;; rde/channels.scm instead and pass #:loom and #:river-loom from it.
;;;
;;; Loom's channel is private and fetched over ssh, by whoever runs the
;;; reconfigure: for `guix system reconfigure' under sudo that is root, so
;;; keep your agent (sudo --preserve-env=SSH_AUTH_SOCK) and make sure
;;; root knows github.com's host key.
;;;
;;; First day (logging in, back to sway, keys, settings for each app):
;;; docs/first-day.md in Loom.  Log out of Loom with Super+Space q Ctrl+e.

(define-module (configs features loom)
  #:use-module (rde features)
  #:use-module ((rde system services greetd) #:prefix greetd:)
  #:use-module (gnu home services)
  #:use-module (gnu home services xdg)
  #:use-module (gnu services)
  #:use-module (gnu system keyboard)
  #:use-module (guix channels)
  #:use-module (guix gexp)
  #:use-module (guix inferior)
  #:use-module (srfi srfi-1)
  #:use-module (ice-9 match)
  #:export (feature-loom
            %loom-channels))


;;;
;;; Where Loom comes from.
;;;

(define %loom-channels
  ;; Bump `loom' to a newer commit of Loom's main to update; the Guix
  ;; commit is the one Loom is tested against (its channels.scm).
  (list
   (channel
    (name 'guix)
    (url "https://git.savannah.gnu.org/git/guix.git")
    (commit "83e17abe25083c8890d5dd9576e6d4a951f85945")
    (introduction
     (make-channel-introduction
      "9edb3f66fd807b096b48283debdcddccfea34bad"
      (openpgp-fingerprint
       "BBB0 2DDF 2CEA F6A8 0D1D  E643 A2A0 6DF2 A33A 54FA"))))
   ;; Neither of these two has a channel introduction, so Guix warns that
   ;; it cannot authenticate them; their commits are pinned instead.
   (channel
    (name 'guile-wayland)
    (url "https://github.com/guile-wayland/guile-wayland")
    (commit "9c917b4d35debe33051fd11a6521f2d7672b4024"))
   (channel
    (name 'guile-bytestructure-class)
    (url "https://github.com/Z572/guile-bytestructure-class")
    (commit "b95a6adfa22d3be61d30c05f6034d5e7eb780d5d"))
   (channel
    (name 'loom)
    (url "git@github.com:laszlokr/loom.git")
    (commit "1771dad573c7195280a5606c0f2cb1ec94c69a88"))))

(define (loom-package channels name)
  (match (lookup-inferior-packages (inferior-for-channels channels) name)
    ((package . _) package)
    (() (error "Loom's channel has no package" name))))


;;;
;;; The feature.
;;;

(define (keyboard-settings layout hyper)
  "Loom's set-keyboard! call for rde's keyboard LAYOUT (or none)."
  (if layout
      `(set-keyboard! #:layout ,(keyboard-layout-name layout)
                      #:variant ,(keyboard-layout-variant layout)
                      #:options ',(keyboard-layout-options layout)
                      #:hyper ,hyper)
      `(set-keyboard! #:hyper ,hyper)))

(define* (feature-loom
          #:key
          loom
          river-loom
          (hyper "RALT")
          (init-extra '())
          (spaces #f)
          (channels %loom-channels))
  "Add a greetd session that runs river-loom with Loom as its window
manager.  LOOM and RIVER-LOOM default to the packages of Loom's channel,
built by a Guix of CHANNELS (an inferior).
HYPER is the XKB key that becomes Hyper (Right Alt; #f for none).
INIT-EXTRA is a list of expressions appended to ~/.config/loom/init.scm,
which otherwise only sets the keyboard from rde's keyboard-layout.
SPACES, if given, is a file-like object installed as
~/.config/loom/spaces.scm (local spaces and their grants)."

  ;; inferior-for-channels caches, so these build that Guix once.
  (define (loom*) (or loom (loom-package channels "loom")))
  (define (river-loom*) (or river-loom (loom-package channels "river-loom")))

  (define env-vars
    `(("XDG_SESSION_TYPE" . "wayland")
      ("XDG_CURRENT_DESKTOP" . "river")
      ("RTC_USE_PIPEWIRE" . "true")
      ("SDL_VIDEODRIVER" . "wayland")
      ("MOZ_ENABLE_WAYLAND" . "1")
      ("CLUTTER_BACKEND" . "wayland")
      ("ELM_ENGINE" . "wayland_egl")
      ("ECORE_EVAS_ENGINE" . "wayland-egl")
      ("QT_QPA_PLATFORM" . "wayland-egl")
      ("_JAVA_AWT_WM_NONREPARENTING" . "1")))

  (define (loom-greetd-login-session)
    (greetd:greetd-login-session
     (name "loom")
     (command (file-append (river-loom*) "/bin/river"))
     ;; river runs this once it is up: Loom connects as its window manager.
     (command-args (list "-no-xwayland" "-c" (file-append (loom*) "/bin/loom")))
     (extra-env env-vars)
     (xdg-session-type "wayland")))

  (define (loom-home-services config)
    (define init
      (plain-file
       "loom-init.scm"
       (with-output-to-string
         (lambda ()
           (display ";;; Made by feature-loom (guix-config); changes here are lost.\n")
           (for-each (lambda (x) (write x) (newline))
                     (append
                      '((use-modules (loom keymap)))
                      (list (keyboard-settings (get-value 'keyboard-layout config #f)
                                               hyper))
                      init-extra))))))
    (list
     (simple-service
      'loom-config-files
      home-xdg-configuration-files-service-type
      (append
       `(("loom/init.scm" ,init))
       (if spaces `(("loom/spaces.scm" ,spaces)) '())))))
  ;; Loom and river-loom stay out of the home profile: the session starts
  ;; them by store path, and Loom's propagated Guile libraries (from the
  ;; newer Guix) would clash with the profile's own (guile-ares-rs).

  (define (loom-system-services config)
    (list
     (simple-service
      'loom-greetd-login-session
      greetd:greetd-greeter-service-type
      (list (greetd:greetd-login-session-with-dbus
             (loom-greetd-login-session)
             (get-value 'dbus config))))))

  (feature
   (name 'loom)
   (values `((loom . #t)))
   (home-services-getter loom-home-services)
   (system-services-getter loom-system-services)))
