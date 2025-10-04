;; golden-hour-food-temperature-calculator.clar
;; Determines optimal lighting conditions while your dinner gets cold
;; No cross-contract calls. No trait usage.

(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-BAD-PARAMS (err u101))
(define-constant ERR-NOT-FOUND (err u102))
(define-constant ERR-ALREADY (err u103))

;; Fixed-point math configuration (scale = 1000 => 3 decimal places)
(define-constant SCALE u1000)

(define-constant ONE    u1000)
(define-constant TWO    u2000)
(define-constant THREE  u3000)
(define-constant FIVE   u5000)
(define-constant TEN    u10000)

(define-constant DEFAULT-DECAY-RATE u25)            ;; 0.025 per minute (in per-1000)
(define-constant DEFAULT-GOLDEN-START u1020)        ;; 17:00 => 17*60 = 1020 minutes
(define-constant DEFAULT-GOLDEN-END   u1140)        ;; 19:00 => 19*60 = 1140 minutes

(define-data-var admin principal tx-sender)

;; Global settings
(define-data-var decay-rate-per-k uint u25)               ;; fp per 1000 (25 -> 0.025)
(define-data-var golden-start-minute uint u1020)
(define-data-var golden-end-minute uint u1140)

;; Session keyed by user, each session tracks a dish/photo session
(define-map sessions
  { user: principal }
  { started-at: uint, initial-temp: uint, ambient-temp: uint, food-type: (string-ascii 32) })

;; Per-user scoring history
(define-map photo-scores
  { user: principal, index: uint }
  { at: uint, lighting-score: uint, freshness-score: uint, composite: uint })

(define-map user-counters
  { user: principal }
  { next-index: uint })

;; Utility: ensure only admin
(define-private (assert-admin)
  (if (is-eq tx-sender (var-get admin)) (ok true) ERR-NOT-AUTHORIZED))

;; Utility: fixed-point multiply => (a*b)/SCALE
(define-private (fp-mul (a uint) (b uint))
  (/ (* a b) SCALE))

;; Utility: fixed-point divide => (a*SCALE)/b
(define-private (fp-div (a uint) (b uint))
  (if (is-eq b u0)
      u0
      (/ (* a SCALE) b)))

;; Clamp value to range [min, max]
(define-private (clamp (x uint) (mn uint) (mx uint))
  (if (< x mn) mn (if (> x mx) mx x)))

;; Linear temperature decay model:
;; temp(t) = ambient + (initial-ambient) * max(0, 1 - rate * t)
;; All fixed-point scaled by SCALE for internal fractional math
(define-private (estimate-temp (initial-temp uint) (ambient-temp uint) (elapsed-min uint))
  (let
    (
      (ini initial-temp)
      (amb ambient-temp)
      (diff (if (> initial-temp ambient-temp) (- initial-temp ambient-temp) u0))
      (rate (var-get decay-rate-per-k))           ;; e.g., 25 => 0.025
      (rt   (fp-div rate SCALE))                   ;; normalize rate (now in fp)
      (t    elapsed-min)
      (rt-t (fp-mul rt (* t SCALE))) ;; rt * t
      (one  ONE)
      (remain (if (> rt-t one) u0 (- one rt-t)))
      (remain-raw (/ (* remain diff) ONE))
    )
    (+ amb remain-raw)
  )
)

;; Lighting quality based on time of day (minute-of-day)
;; Within golden hour window => score peaks at center, cosine-like approximation via piecewise triangle
;; Output in [0, 1000]
(define-private (lighting-score (minute-of-day uint))
  (let
    (
      (gs (var-get golden-start-minute))
      (ge (var-get golden-end-minute))
    )
    (if (or (< minute-of-day gs) (> minute-of-day ge))
        u100     ;; non-golden baseline
        (let
          (
            (mid (/ (+ gs ge) u2))
            (half (/ (- ge gs) u2))
            (dist (if (> minute-of-day mid) (- minute-of-day mid) (- mid minute-of-day)))
          )
          ;; Triangle peak at 1000, linearly decreased to 200 at edges
          (let ((peak u1000) (edge u200))
            (if (> dist half)
                edge
                (- peak (/ (* (- peak edge) dist) half)))
          )
        )
    )
  )
)

;; Freshness score: 1000 when initial, trending towards 200 when at ambient
(define-private (freshness-score (initial-temp uint) (current-temp uint) (ambient-temp uint))
  (let
    (
      (peak u1000)
      (edge u200)
      (range (if (> initial-temp ambient-temp) (- initial-temp ambient-temp) u1))
      (delta (if (> current-temp ambient-temp) (- current-temp ambient-temp) u0))
    )
    (+ edge (/ (* (- peak edge) delta) range))
  )
)

;; Composite scoring (weighted average): 60% lighting, 40% freshness
(define-private (composite-score (l uint) (f uint))
  (let ((lw u600) (fw u400))
    (/ (+ (* l lw) (* f fw)) u1000)))

;; Admin functions
(define-public (set-admin (new-admin principal))
  (begin
    (asserts! (is-ok (assert-admin)) ERR-NOT-AUTHORIZED)
    (var-set admin new-admin)
    (ok true)
  )
)

(define-public (configure (new-decay-rate uint) (new-start-minute uint) (new-end-minute uint))
  (begin
    (asserts! (is-ok (assert-admin)) ERR-NOT-AUTHORIZED)
    (asserts! (< new-start-minute new-end-minute) ERR-BAD-PARAMS)
    (var-set decay-rate-per-k new-decay-rate)
    (var-set golden-start-minute new-start-minute)
    (var-set golden-end-minute new-end-minute)
    (ok true)
  )
)

;; User flow
;; 1) start-session
;; 2) evaluate at any later time to compute lighting/freshness/composite and store score

(define-public (start-session (started-at uint) (initial-temp uint) (ambient-temp uint) (food-type (string-ascii 32)))
  (let
    ((key { user: tx-sender }))
    (match (map-get? sessions key)
      key-exists (err u103)
      (begin
        (map-set sessions key { started-at: started-at, initial-temp: initial-temp, ambient-temp: ambient-temp, food-type: food-type })
        (map-set user-counters key { next-index: u0 })
        (ok true)
      )
    )
  )
)

(define-read-only (get-session (user principal))
  (map-get? sessions { user: user }))

(define-read-only (get-settings)
  { decay-rate-per-k: (var-get decay-rate-per-k), golden-start-minute: (var-get golden-start-minute), golden-end-minute: (var-get golden-end-minute), admin: (var-get admin) })

(define-private (inc-index (user principal))
  (let
    ((c (default-to { next-index: u0 } (map-get? user-counters { user: user }))))
    (begin
      (map-set user-counters { user: user } { next-index: (+ u1 (get next-index c)) })
      (get next-index c)
    )
  )
)

(define-public (evaluate (now-minute-of-day uint) (now-timestamp uint))
  (let
    ((key { user: tx-sender }))
    (match (map-get? sessions key)
      session
      (let
        (
          (elapsed (if (> now-timestamp (get started-at session)) (- now-timestamp (get started-at session)) u0))
          (curr-temp (estimate-temp (get initial-temp session) (get ambient-temp session) elapsed))
          (l (lighting-score now-minute-of-day))
          (f (freshness-score (get initial-temp session) curr-temp (get ambient-temp session)))
          (comp (composite-score l f))
          (idx (inc-index tx-sender))
        )
        (begin
          (map-set photo-scores { user: tx-sender, index: idx } { at: now-timestamp, lighting-score: l, freshness-score: f, composite: comp })
          (ok { temperature: curr-temp, lighting: l, freshness: f, composite: comp, index: idx })
        )
      )
      ERR-NOT-FOUND
    )
  )
)

(define-read-only (get-score (user principal) (index uint))
  (map-get? photo-scores { user: user, index: index }))

;; Helper views
(define-read-only (predict (initial-temp uint) (ambient-temp uint) (elapsed-min uint) (minute-of-day uint))
  (let
    ((t (estimate-temp initial-temp ambient-temp elapsed-min))
     (l (lighting-score minute-of-day))
     (f (freshness-score initial-temp t ambient-temp)))
    { temperature: t, lighting: l, freshness: f, composite: (composite-score l f) }
  )
)

;; Maintenance: allow user to clear their session
(define-public (end-session)
  (let ((key { user: tx-sender }))
    (begin
      (map-delete sessions key)
      (ok true)
    )
  )
)

;; Prevent accidental initialization errors on deploy
(define-read-only (contract-info)
  { name: "golden-hour-food-temperature-calculator", version: "1.0.0", scale: SCALE })

;; title: golden-hour-food-temperature-calculator
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

